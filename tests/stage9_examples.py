"""Stage 9: realistic stateful examples through the whole pipeline.

Two examples, both written as ordinary Odin and extracted by raven-ir:
  tab_focus      three tab slots, asynchronous loads, late (stale) completions, focus
  bounded_layout viewport + sidebar / main / inspector, squeeze and hide to fit, u64 arithmetic

Phases (STAGE9_PHASES=check,diff,verify,replay,prove,negative,mutants,skills runs a subset;
positional phase names work too; default: all):
  check     extractions are current (check-quint / check-lean) and tampering is rejected, the
            generated adapters are current, the handwritten harnesses typecheck
  diff      real Quint and real Lean evaluate the extractions and agree with the IR evaluator
  verify    Quint enumerates layout paths to depth two. Veil checks all tab actions and
            the gap regression. Re-extracted Odin mutants must violate a named invariant
  replay    real Quint traces replay on the compiled Odin; native mutants are caught, shrunk and
            kept under tests/regression
  prove     the universal Lean proofs compile (warnings are errors) and pass the axiom audit
  negative  sorry, a custom axiom, a false theorem and a hand-edited extraction fail
  mutants   each re-extracted Odin mutant breaks a named theorem of the unchanged proof file
  skills    .claude/skills and .codex/skills are byte-identical and cover raven-ir

RAVEN_UPDATE=1 rewrites the checked-in regression traces. RAVEN_PY_SKIP_MODEL_CHECK=1 skips the
Veil runs of `verify` (witnesses and everything else still run).

Run from the repository root: mise exec -- python tests/stage9_examples.py
"""

from __future__ import annotations

import filecmp
import json
import os
import re
import shutil
import subprocess
from concurrent.futures import ThreadPoolExecutor
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

from _port_base_common import sed_first, verify_counterexample, verify_state_count
from _port_extract_common import (
    ATTR,
    RAVEN_IR,
    RAVEN_LEAN,
    RAVEN_QUINT,
    ROOT,
    SKIP_MODEL_CHECK,
    Harness,
    copytree,
    eprint,
    ensure_lean_on_path,
    fail,
    main,
    phases_from,
    read_text,
    replace_once,
    run_both_to,
    run_capture,
    same_bytes,
    say,
)


@dataclass
class Mutant:
    name: str
    old: str
    new: str
    invariant: str  # Veil and refute must report a violation of this invariant
    theorem: str  # this theorem of the unchanged proof file must fail
    replay_pattern: str  # the native mutant must fail replay with this diagnostic
    regression: str


@dataclass
class Example:
    name: str  # directory under examples/
    quint_module: str  # file stem of the extracted Quint module
    lean_file: str  # file stem of the extracted Lean module
    spec: str
    spec_main: str
    proofs: str
    max_steps: int
    witnesses: list[tuple[str, str, str]]  # (invariant, trace prefix, marker the trace must contain)
    random_traces: int
    random_steps: int
    mutants: list[Mutant]
    forbidden_lean: list[str] = field(default_factory=list)

    @property
    def src(self) -> str:
        return f"examples/{self.name}"

    @property
    def odin(self) -> str:
        return f"{self.src}/{self.name}.odin"

    @property
    def quint(self) -> str:
        return f"specs/extracted/{self.quint_module}.qnt"

    @property
    def lean(self) -> str:
        return f"proofs/extracted/{self.lean_file}.lean"

    @property
    def replay(self) -> str:
        return f"{self.src}/replay"


TAB = Example(
    name="tab_focus",
    quint_module="tab_focus",
    lean_file="TabFocus",
    spec="specs/tab_focus_spec.qnt",
    spec_main="tab_focus_spec",
    proofs="proofs/TabFocusProofs.lean",
    max_steps=4,
    witnesses=[
        ("never_ready", "ready_", '"Tab_Status_Ready"'),
        ("never_stale_dropped", "stale_", '"Complete"'),
        ("never_refocused", "refocus_", '"Close"'),
    ],
    random_traces=300,
    random_steps=5,
    mutants=[
        Mutant(
            "forget_request_epoch",
            "return t.status == .Loading && t.pending_epoch == req_epoch",
            "return t.status == .Loading",
            "stale_completion_ignored",
            "stale_completion_is_noop",
            r"field st\.tab[0-2]\.status: expected",
            "tests/regression/tab_forget_request_epoch.itf.json",
        ),
        Mutant(
            "close_loses_focus",
            "rest := s^\n        s.active = first_open(rest)",
            "s.active = .None",
            "focus_total",
            "close_updates_focus_safely",
            r"field st\.active: expected",
            "tests/regression/tab_close_loses_focus.itf.json",
        ),
    ],
)

LAYOUT = Example(
    name="bounded_layout",
    quint_module="bounded_layout",
    lean_file="BoundedLayout",
    spec="specs/bounded_layout_spec.qnt",
    spec_main="bounded_layout_spec",
    proofs="proofs/BoundedLayoutProofs.lean",
    max_steps=2,
    witnesses=[
        ("never_inspector_visible", "inspector_", '"Toggle"'),
        ("never_hidden_by_resize", "hidden_", '"Resize"'),
        ("never_squeezed_main", "squeezed_", '"Init"'),
    ],
    random_traces=500,
    random_steps=4,
    mutants=[
        Mutant(
            "drop_gaps",
            "return u64(s.main.min_w) + side_total(s)",
            "return u64(s.main.min_w) + u64(s.sidebar.width) + u64(s.inspector.width)",
            "no_underflow",
            "need_toNat",
            r"field st\.",
            "tests/regression/layout_drop_gaps.itf.json",
        ),
    ],
)

EXAMPLES = [TAB, LAYOUT]

SORRY = "theorem unfinished : 1 = 1 := by\n  sorry"
AXIOM = "axiom all_layouts_are_fine : ∀ n : Nat, n = n + 1\ntheorem cheated (n : Nat) : n = n + 1 := all_layouts_are_fine n"
FALSE_BY_EX = {
    "tab_focus": "theorem every_completion_is_dropped (s : State) (slot : Slot) (r v : UInt32) :\n"
    "    (complete_load s slot r v).2 = false := by\n  simp [complete_load]",
    "bounded_layout": "theorem main_is_always_empty (s : State) : s.main.width = 0 := by\n  simp",
}


def lean_error_theorems(log: str, proof: str) -> list[str]:
    out = subprocess.run(
        [sys.executable, "-I", "tests/lean_error_theorems.py", log, proof], capture_output=True, text=True, check=True
    ).stdout
    return [ln for ln in out.splitlines() if ln]


def witnessed(invariant: str, state: dict) -> bool:
    """Check the reached state itself. Quint can omit the invariant name from stderr."""
    st, prev, last = state["st"], state["prev"], state["last"]
    if invariant == "never_ready":
        return any(st[f"tab{i}"]["status"]["tag"] == "Tab_Status_Ready" for i in range(3))
    if invariant == "never_stale_dropped":
        if last["tag"] != "Complete":
            return False
        completion = last["value"]
        slot = {"Slot_Slot0": "tab0", "Slot_Slot1": "tab1", "Slot_Slot2": "tab2"}[completion["slot"]["tag"]]
        tab = prev[slot]
        return (tab["status"]["tag"] == "Tab_Status_Loading"
                and tab["pending_epoch"] != completion["req"] and st == prev)
    if invariant == "never_refocused":
        old, new = prev["active"]["tag"], st["active"]["tag"]
        return last["tag"] == "Close" and old != new and "Active_Tab_None" not in (old, new)
    if invariant == "never_inspector_visible":
        return st["inspector"]["visible"]
    if invariant == "never_hidden_by_resize":
        return last["tag"] == "Resize" and prev["sidebar"]["visible"] and not st["sidebar"]["visible"]
    if invariant == "never_squeezed_main":
        return int(st["main"]["width"]["#bigint"]) < int(st["main"]["min_w"]["#bigint"])
    raise ValueError(f"unknown witness {invariant}")


sys.path.insert(0, str(ROOT / "scripts"))
from fault_controls import Anchor, gate


PHASES = ("check", "diff", "verify", "replay", "prove", "negative", "mutants", "skills")


def run() -> None:
    ensure_lean_on_path()
    phases = phases_from("STAGE9_PHASES", ",".join(PHASES), sys.argv[1:])

    def phase(name: str) -> bool:
        return name in phases

    with Harness("stage9") as h:
        d = h.dir
        main_olean = os.path.abspath(h.path("olean_main"))
        main_env = {"RAVEN_LEAN_OLEAN": main_olean}

        def expect_failure(pattern: str, argv: list[str], env: dict[str, str] | None = None) -> None:
            h.expect_failure(pattern, argv, env=env)

        def mutate(ex: Example, m: Mutant, *, extract=True) -> Path:
            """Copy of the example under dir/<ex>_<mutant>/ with the mutation applied (exactly
            once), re-extracted to Quint and Lean next to the unchanged harness and proof layout."""
            suffix = "" if extract else "_stale"
            root = Path(d) / f"{ex.name}_{m.name}{suffix}"
            (root / "examples").mkdir(parents=True)
            (root / "specs" / "extracted").mkdir(parents=True)
            (root / "proofs" / "extracted").mkdir(parents=True)
            (root / "olean").mkdir()
            copytree(ex.src, root / "examples" / ex.name)
            os.symlink(ROOT / "quint-odin", root / "quint-odin")
            shutil.copyfile(ex.spec, root / "specs" / Path(ex.spec).name)
            f = root / "examples" / ex.name / f"{ex.name}.odin"
            try:
                replace_once(ex.odin, f, m.old, m.new)
            except Exception:
                fail(f"mutant {ex.name}/{m.name} did not apply")
            if same_bytes(f, ex.odin):
                fail(f"mutant {ex.name}/{m.name} did not change the source")
            if not extract:
                return root
            tree = str(root / "examples" / ex.name)
            with open(os.devnull, "wb") as devnull:
                h.run([RAVEN_IR, "check", tree], stdout=devnull)
            h.run([RAVEN_IR, "extract-quint", tree, "-o", str(root / "specs" / "extracted" / f"{ex.quint_module}.qnt")])
            h.run([RAVEN_IR, "extract-lean", tree, "-o", str(root / "proofs" / "extracted" / f"{ex.lean_file}.lean")])
            return root

        mutant_roots = {}
        anchors = [Anchor(f"{ex.name}/{m.name}", str(ex.odin), m.old) for ex in EXAMPLES for m in ex.mutants]

        def mutant_root(ex, m):
            key = ex.name, m.name
            if key not in mutant_roots:
                mutant_roots[key] = mutate(ex, m)
            return mutant_roots[key]

        # ------------------------------------------------------------------ check
        if phase("check"):
            say("== extractions are current; tampering and drift are rejected ==")
            for ex in EXAMPLES:
                h.run([RAVEN_IR, "check", ex.src])
                h.run([RAVEN_IR, "check-quint", ex.src, ex.quint])
                h.run([RAVEN_IR, "check-lean", ex.src, ex.lean])
                h.run(["quint", "typecheck", ex.quint])
                h.run(["quint", "typecheck", ex.spec])
                h.run([RAVEN_QUINT, "check-codegen", f"{ex.replay}/raven.model.json"])
                run_capture(h, [RAVEN_IR, "extract-quint", ex.src], h.path("again.qnt"))
                run_capture(h, [RAVEN_IR, "extract-lean", ex.src], h.path("again.lean"))
                if not same_bytes(h.path("again.qnt"), ex.quint) or not same_bytes(h.path("again.lean"), ex.lean):
                    fail(f"{ex.name}: extraction is not deterministic or not current")
                quint_text, lean_text = read_text(ex.quint), read_text(ex.lean)
                # hand edits of the extracted code are not the extraction of the Odin source
                edited_q = h.path("edited.qnt")
                Path(edited_q).write_text(sed_first(quint_text, "type State = ", "type State  = "), encoding="utf-8")
                if same_bytes(edited_q, ex.quint):
                    fail(f"{ex.name}: the Quint edit did not apply")
                expect_failure("edited by hand", [RAVEN_IR, "check-quint", ex.src, edited_q])
                edited_l = h.path("edited.lean")
                Path(edited_l).write_text(sed_first(lean_text, "structure State where", "structure State  where"), encoding="utf-8")
                if same_bytes(edited_l, ex.lean):
                    fail(f"{ex.name}: the Lean edit did not apply")
                expect_failure("edited by hand", [RAVEN_IR, "check-lean", ex.src, edited_l])
                # the provenance header edited: the body is intact, the text is not the extraction
                Path(h.path("header.qnt")).write_text(
                    "".join(
                        re.sub(r"^(// source-file: (.*) sha256=.)", r"\g<1>0", ln, count=1)
                        for ln in quint_text.splitlines(keepends=True)
                    ),
                    encoding="utf-8",
                )
                expect_failure("stale", [RAVEN_IR, "check-quint", ex.src, h.path("header.qnt")])
                # the Odin source changed after the extraction (any mutant): both extractions are stale
                m = ex.mutants[0]
                mut_src = str(mutate(ex, m, extract=False) / "examples" / ex.name)
                expect_failure("stale", [RAVEN_IR, "check-quint", mut_src, ex.quint])
                if not h.log_matches("first difference"):
                    fail("the stale check should show the first differing line")
                expect_failure("stale", [RAVEN_IR, "check-lean", mut_src, ex.lean])
                # a generated adapter edited by hand is detected
                adapters = sorted(Path(ex.replay).glob("*_adapter.gen.odin"))
                if len(adapters) != 1:
                    fail(f"{ex.name}: expected one generated adapter")
                tampered = Path(d) / f"tampered_{ex.name}"
                copytree(ex.replay, tampered)
                (tampered / adapters[0].name).write_text(
                    read_text(adapters[0]).replace("package main", "package main\n// edited", 1), encoding="utf-8"
                )
                expect_failure("stale|edited|fingerprint", [RAVEN_QUINT, "check-codegen", str(tampered / "raven.model.json")])
                say(f"{ex.name}: extractions current, tampering rejected")

        # ------------------------------------------------------------------- diff
        if phase("diff"):
            say("== differential: real Quint and real Lean on the extractions vs the IR evaluator ==")
            absroot = str(ROOT)
            for ex in EXAMPLES:
                root = f"{d}/vec_{ex.name}"
                Path(root, "proofs", "extracted").mkdir(parents=True)
                Path(root, "olean").mkdir()
                h.run([RAVEN_IR, "extract-quint", ex.src, "--module", "corpus", "-o", f"{root}/corpus.qnt"])
                h.run(["quint", "typecheck", f"{root}/corpus.qnt"], stdout=subprocess.DEVNULL)
                h.run([RAVEN_IR, "quint-vectors", "--count", "40", ex.src, "--module", "corpus", "-o", f"{root}/corpus_vectors.qnt"])
                code = run_both_to(
                    h, ["quint", "test", f"{root}/corpus_vectors.qnt", "--main", "corpus_vectors", "--match", "vec_.*"], f"{root}/quint.log"
                )
                if code != 0:
                    eprint(read_text(f"{root}/quint.log"))
                    fail(f"{ex.name}: extracted Quint disagrees with the IR evaluator")
                groups = read_text(f"{root}/quint.log").count(" passed ")
                h.run([RAVEN_IR, "extract-lean", ex.src, "--module", "Corpus", "-o", f"{root}/proofs/extracted/Corpus.lean"])
                env = {"RAVEN_LEAN_SRC": root, "RAVEN_LEAN_OLEAN": f"{root}/olean"}
                if run_both_to(h, [RAVEN_LEAN, "olean", f"{root}/proofs/extracted/Corpus.lean"], f"{root}/build.log", env) != 0:
                    eprint(read_text(f"{root}/build.log"))
                    fail(f"{ex.name}: the Lean extraction does not compile")
                h.run([RAVEN_IR, "lean-vectors", "--count", "40", ex.src, "--module", "Corpus", "-o", f"{root}/vectors.lean"])
                code = run_both_to(h, ["lean", f"{root}/vectors.lean"], f"{root}/lean.log", {"LEAN_PATH": f"{absroot}/{root}/olean"})
                if code != 0:
                    eprint("\n".join(read_text(f"{root}/lean.log").splitlines()[:40]))
                    fail(f"{ex.name}: extracted Lean disagrees with the IR evaluator")
                guards = sum(1 for ln in read_text(f"{root}/vectors.lean").splitlines() if ln.startswith("#guard"))
                say(f"{ex.name}: {groups} Quint vector groups, {guards} Lean vectors, 0 disagreements")

        # ----------------------------------------------------------------- verify
        def verify_cmd(spec: str, ex: Example, invariant: str, actions=()) -> list[str]:
            return [RAVEN_QUINT, "verify", spec, "--main", ex.spec_main, *actions, "--invariant", invariant]

        traces_dir = Path(d) / "traces"
        traces_dir.mkdir()

        def witness(ex: Example, invariant: str, prefix: str, marker: str) -> None:
            """A run that violates the invariant: proof that the state it excludes is reachable."""
            log = h.path("witness.log")
            code = run_both_to(
                h,
                [
                    "quint", "run", ex.spec, "--main", ex.spec_main, "--invariant", invariant,
                    "--max-samples", "40000", "--n-traces", "2", "--max-steps", str(ex.max_steps), "--seed", "5",
                    "--backend", "rust", "--out-itf", f"{traces_dir}/{ex.name}_{prefix}{{seq}}.itf.json",
                    "--verbosity", "1",
                ],
                log,
            )  # fmt: skip
            if code == 0:
                eprint(read_text(log))
                fail(f"{ex.name}: {invariant} holds: the states it excludes are unreachable, the harness is vacuous")
            if code != 1 or "Invariant violated" not in read_text(log):
                eprint(read_text(log))
                fail(f"{ex.name}: {invariant}: no violation reported")
            files = list(traces_dir.glob(f"{ex.name}_{prefix}*.itf.json"))
            traces = [json.loads(read_text(path)) for path in files]
            if not any(trace["#meta"]["status"] == "violation"
                       and any(witnessed(invariant, state) for state in trace["states"])
                       for trace in traces):
                fail(f"{ex.name}: no trace demonstrates {invariant} ({marker})")

        if phase("verify"):
            say("== exhaustive layout safety over 8 starts and 20 choices per step ==")
            test = ["quint", "test", "--match", "layoutExhaustiveTest"]
            if h.run_to_log([*test, LAYOUT.spec]) != 0 or "ok layoutExhaustiveTest passed" not in h.log_text():
                eprint(h.log_text())
                fail("the exhaustive layout test did not pass")
            say("bounded_layout: all 3,200 paths and their prefixes satisfy safe")
            def path_controls():
                for m in LAYOUT.mutants:
                    spec = mutant_root(LAYOUT, m) / LAYOUT.spec
                    rc = h.run_to_log([*test, str(spec)])
                    if rc != 1 or "layoutExhaustiveTest failed" not in h.log_text() or "QNT508" not in h.log_text():
                        eprint(h.log_text())
                        fail(f"layout paths did not detect {m.name}")
            gate("test:examples", 1, anchors, path_controls, root=ROOT)

        if phase("verify") and SKIP_MODEL_CHECK:
            say("== verify: Veil skipped (RAVEN_PY_SKIP_MODEL_CHECK=1) ==")
        elif phase("verify"):
            say("== independent invariants (Veil) ==")
            gap = ["--init", "gapInit", "--step", "gapStep"]
            for ex in EXAMPLES:
                verify_state_count(h, verify_cmd(ex.spec, ex, "safe"), ex.spec, ["safe"], 608 if ex == LAYOUT else 6491)
                if ex == LAYOUT:
                    verify_state_count(h, verify_cmd(ex.spec, ex, "safe", gap), ex.spec, ["safe"], 3)
            def model_controls():
                say("== mutants of the Odin source are re-extracted and must violate a named invariant ==")
                for ex in EXAMPLES:
                    for m in ex.mutants:
                        spec = f"{mutant_root(ex, m)}/specs/{Path(ex.spec).name}"
                        actions = gap if ex == LAYOUT else []
                        verify_counterexample(h, verify_cmd(spec, ex, m.invariant, actions), m.invariant)
                        h.run([RAVEN_QUINT, "refute", spec, m.invariant, "--main", ex.spec_main, *actions])
                        say(f"{ex.name}/{m.name}: counterexample against {m.invariant}")
            gate("test:examples", len(EXAMPLES), anchors, model_controls, root=ROOT)

        if phase("verify") or phase("replay"):
            say("== reachability witnesses (the harnesses are not vacuous) ==")
            for ex in EXAMPLES:
                for inv, prefix, marker in ex.witnesses:
                    h.run([RAVEN_QUINT, "refute", ex.spec, inv, "--main", ex.spec_main])
                    if phase("replay"):
                        witness(ex, inv, prefix, marker)
                say(f"{ex.name}: {', '.join(w[0] for w in ex.witnesses)} are reachable")

        # ----------------------------------------------------------------- replay
        if phase("replay"):
            say("== native replay of real Quint traces on the compiled packages ==")
            for ex in EXAMPLES:
                replay_bin = h.path(f"{ex.name}_replay")
                h.run(["odin", "check", ex.replay, "-vet", ATTR])
                h.run(["odin", "build", ex.replay, f"-out:{replay_bin}", "-o:none", ATTR])
                h.run(
                    [
                        "quint", "run", ex.spec, "--main", ex.spec_main, "--invariant", "safe",
                        "--max-samples", str(ex.random_traces), "--n-traces", str(ex.random_traces),
                        "--max-steps", str(ex.random_steps), "--seed", "11", "--backend", "rust",
                        "--out-itf", f"{traces_dir}/{ex.name}_rand_{{seq}}.itf.json", "--verbosity", "1",
                    ]
                )  # fmt: skip
                random_traces = sorted(str(p) for p in traces_dir.glob(f"{ex.name}_rand_*.itf.json"))
                witness_traces = [
                    str(p) for w in ex.witnesses for p in sorted(traces_dir.glob(f"{ex.name}_{w[1]}*.itf.json"))
                ]
                if len(random_traces) != ex.random_traces or len(witness_traces) < 2 * len(ex.witnesses):
                    fail(f"{ex.name}: incomplete trace sets ({len(random_traces)} random, {len(witness_traces)} witness)")
                h.run([replay_bin, *random_traces, *witness_traces])
                say(f"{ex.name}: {len(random_traces)} random + {len(witness_traces)} witness traces replay identically")
                def replay_controls():
                    all_traces = [*random_traces, *witness_traces]
                    for m in ex.mutants:
                        root = mutant_root(ex, m)
                        mutant_bin = h.path(f"{ex.name}_{m.name}_replay")
                        source = str(root / "examples" / ex.name / "replay")
                        h.run(["odin", "check", source, "-vet", ATTR])
                        h.run(["odin", "build", source, f"-out:{mutant_bin}", "-o:none", ATTR])
                        failing = h.first_failing(mutant_bin, all_traces)
                        if not failing:
                            fail(f"{ex.name}/{m.name}: no trace killed the native mutant")
                        expect_failure(m.replay_pattern, [mutant_bin, failing])
                        print(h.log_text(), end="", flush=True)
                        short = h.path(f"{ex.name}_{m.name}.short.json")
                        h.run(["bin/raven-quint", "shrink", failing, short, "--runner", mutant_bin])
                        expect_failure(m.replay_pattern, [mutant_bin, short])
                        h.run([replay_bin, short])  # the clean implementation accepts the shrunk trace
                        if os.environ.get("RAVEN_UPDATE") == "1":
                            shutil.copyfile(short, m.regression)
                        expect_failure(m.replay_pattern, [mutant_bin, m.regression])
                        orig = len(json.loads(read_text(failing))["states"])
                        shrunk = len(json.loads(read_text(short))["states"])
                        say(f"{ex.name}/{m.name}: shrunk {orig} -> {shrunk} states")
                        if shrunk > orig:
                            fail(f"{ex.name}/{m.name}: the shrunk trace is longer than the original")
                gate("test:examples", len(random_traces) + len(witness_traces),
                     [Anchor(m.name, str(ex.odin), m.old) for m in ex.mutants], replay_controls, root=ROOT)

                for m in ex.mutants:
                    if not Path(m.regression).is_file():
                        fail(f"missing regression trace {m.regression} (RAVEN_UPDATE=1 writes it)")
                    h.run([replay_bin, m.regression])

        # ------------------------------------------------------------------ prove
        proofs_text = {ex.name: read_text(ex.proofs) for ex in EXAMPLES}
        if phase("prove"):
            say("== universal proofs over the extracted definitions; pure-kernel axiom audit ==")
            for ex in EXAMPLES:
                h.run([RAVEN_LEAN, "prove", ex.proofs], env=main_env)
                lines = proofs_text[ex.name].splitlines()
                if not any(ln.startswith(f"import proofs.extracted.{ex.lean_file}") for ln in lines):
                    fail(f"{ex.name}: the proofs do not import the extraction")
                for ln in lines:
                    if re.match(r"^(axiom|opaque|noncomputable|unsafe|partial|@\[implemented_by|@\[extern|native_decide)", ln):
                        fail(f"{ex.name}: the proof file uses a construct the audit forbids: {ln}")
                required = [m.theorem for m in ex.mutants]
                for theorem in required:
                    if not any(re.match(rf"^theorem {re.escape(theorem)}\b", ln) for ln in lines):
                        fail(f"{ex.name}: missing theorem {theorem}")
                count = sum(1 for ln in lines if ln.startswith("theorem"))
                say(f"{ex.name}: {count} stated theorems over {ex.lean}")

        def proof_variant(ex: Example, name: str, text: str) -> str:
            Path(d, "neg").mkdir(exist_ok=True)
            path = f"{d}/neg/{ex.name}_{name}.lean"
            Path(path).write_text(proofs_text[ex.name] + f"\n{text}\n", encoding="utf-8")
            return path

        if phase("negative"):
            say("== unfinished, axiomatic, false and untrusted proofs fail closed ==")
            for ex in EXAMPLES:
                expect_failure("sorry", [RAVEN_LEAN, "prove", proof_variant(ex, "sorry", SORRY)], env=main_env)
                expect_failure(
                    "custom axiom|all_layouts_are_fine",
                    [RAVEN_LEAN, "prove", proof_variant(ex, "axiom", AXIOM)],
                    env=main_env,
                )
                false_path = proof_variant(ex, "false", FALSE_BY_EX[ex.name])
                expect_failure("error", [RAVEN_LEAN, "prove", false_path], env=main_env)
                failed = lean_error_theorems(h.log, false_path)
                if len(failed) != 1:
                    fail(f"{ex.name}: the false theorem broke other declarations: {' '.join(failed)}")
                say(f"{ex.name}: failing declaration of the false theorem: {failed[0]}")
                edited = h.path(f"{ex.name}_edited.lean")
                replace_once(ex.lean, edited, "structure State where", "structure State  where")
                expect_failure("edited by hand", [RAVEN_IR, "check-lean", ex.src, edited])
            say("negative gates ok")

        # ---------------------------------------------------------------- mutants
        def theorem_controls():
            say("== re-extracted Odin mutants break the unchanged proofs ==")
            for ex in EXAMPLES:
                if not phase("prove"):
                    with open(os.devnull, "wb") as devnull:
                        h.run([RAVEN_LEAN, "prove", ex.proofs], env=main_env, stdout=devnull)
                total = sum(1 for ln in proofs_text[ex.name].splitlines() if ln.startswith("theorem"))
                for m in ex.mutants:
                    root = mutant_root(ex, m)
                    expect_failure(
                        "error",
                        [RAVEN_LEAN, "prove", ex.proofs],
                        env={"RAVEN_LEAN_SRC": str(root), "RAVEN_LEAN_OLEAN": f"{root}/olean"},
                    )
                    failed = lean_error_theorems(h.log, ex.proofs)
                    if m.theorem not in failed:
                        eprint("\n".join(failed))
                        fail(f"{ex.name}/{m.name} did not break {m.theorem}")
                    say(f"{ex.name}/{m.name}: breaks {m.theorem} ({len(failed)} of {total} declarations fail)")

        if phase("mutants"):
            if sys.argv[1:] == ["mutants"]:
                theorem_controls()
            else:
                if not phase("prove"):
                    for ex in EXAMPLES:
                        h.run([RAVEN_LEAN, "prove", ex.proofs], env=main_env)
                gate("test:examples", len(EXAMPLES), anchors, theorem_controls, root=ROOT)

        # ----------------------------------------------------------------- skills
        if phase("skills"):
            say("== agent skills are identical and cover every tool ==")

            def same_tree(cmp: filecmp.dircmp) -> bool:
                return (
                    not cmp.left_only
                    and not cmp.right_only
                    and not cmp.diff_files
                    and not cmp.funny_files
                    and all(same_tree(sub) for sub in cmp.subdirs.values())
                )

            cmp = filecmp.dircmp(".claude/skills", ".codex/skills", ignore=[])
            if not same_tree(cmp):
                fail("`.claude/skills` and `.codex/skills` differ")
            for skill in ("odin-coding", "raven-quint", "raven-lean", "raven-ir"):
                text = read_text(f".claude/skills/{skill}/SKILL.md")
                if not text.startswith("---"):
                    fail(f"skill {skill} has no frontmatter")
            ir_skill = read_text(".claude/skills/raven-ir/SKILL.md")
            for needle in ("extract-quint", "extract-lean", "check-quint", "check-lean", "tab_focus", "bounded_layout"):
                if needle not in ir_skill:
                    fail(f"the raven-ir skill does not mention {needle}")
            say("skills identical")


def run_default():
    # Verification and replay share refutations. Proof controls share the
    # clean proof. Each remaining phase has its own working directory.
    groups = (("check",), ("diff",), ("verify", "replay"), ("prove", "mutants"), ("negative",), ("skills",))
    if [phase for phase in PHASES if sum(phase in group for group in groups) != 1]:
        fail("stage 9 phases do not run exactly once")
    workers = max(1, min(2, int(os.environ.get("MISE_JOBS", "2"))))

    def child(group):
        started = time.monotonic()
        result = subprocess.run([sys.executable, "-B", __file__, *group], cwd=ROOT,
                                capture_output=True, text=True, timeout=1800)
        return result, time.monotonic() - started

    with ThreadPoolExecutor(workers) as pool:
        pending = [pool.submit(child, group) for group in groups]
        failed = []
        for group, job in zip(groups, pending, strict=True):
            result, elapsed = job.result()
            say(f"== {', '.join(group)}: exit {result.returncode} in {elapsed:.1f} s ==")
            print(result.stdout, end="", flush=True)
            print(result.stderr, file=sys.stderr, end="", flush=True)
            if result.returncode:
                failed.extend(group)
        if failed:
            fail("failed phases: " + ", ".join(failed))


if __name__ == "__main__":
    selected = bool(sys.argv[1:]) or "STAGE9_PHASES" in os.environ
    main(run if selected else run_default, "stage 9")
