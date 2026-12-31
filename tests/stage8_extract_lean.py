"""Stage 8: Lean 4 extracted from Odin through raven-ir, and proofs over the extraction.
  unit      odin test ir: determinism, header hash, naming, fault classification, vectors
  check     the extraction is current (check-lean); edited / stale / foreign files are rejected
  build     the extraction compiles under -DwarningAsError and passes the definition audit
  diff      real Lean evaluates the extracted code of the gate controller, the lamp timer and every
            valid corpus package and agrees with the IR evaluator on boundary and random inputs
            (results and faults); a tampered primitive is caught by the same vectors
  prove     proofs/GateControllerProofs.lean (universal statements over the extracted definitions)
            compiles with -DwarningAsError and passes the axiom audit
  negative  sorry, a custom axiom, a false theorem, native_decide and a hand-edited extraction fail
  mutants   each re-extracted Odin mutant breaks a named theorem of the unchanged proof file
STAGE8_PHASES=unit,check,... runs a subset (default: all); phases may also be given as arguments:
  mise exec -- python tests/stage8_extract_lean.py check build

Run from the repository root: mise exec -- python tests/stage8_extract_lean.py
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

from _port_base_common import sed_first
from _port_extract_common import (
    RAVEN_IR,
    RAVEN_LEAN,
    ROOT,
    Harness,
    copytree,
    eprint,
    ensure_lean_on_path,
    fail,
    main,
    odin_unit_tests,
    phases_from,
    read_text,
    replace_once,
    run_both_to,
    run_capture,
    same_bytes,
    say,
)

GATE = "examples/gate_controller"
GATE_SRC = f"{GATE}/gate_controller.odin"
EXTRACTED = "proofs/extracted/GateController.lean"
PROOFS = "proofs/GateControllerProofs.lean"
SORRY_THEOREM = "theorem unfinished (s : State) : s.threshold = s.threshold := by\n  sorry"
AXIOM_THEOREM = "axiom gate_is_always_safe : ∀ s : State, GateInv s\ntheorem cheated (s : State) : GateInv s := gate_is_always_safe s"
FALSE_THEOREM = "theorem sensor_always_safe (p : UInt16) (t : Int32) : safe_to_open p t = true := by\n  simp [safe_to_open]"
NATIVE_THEOREM = "theorem by_reduction : (3 : Nat) + 4 = 7 := by native_decide"
IMPLEMENTED = (
    "def swapped (n : Nat) : Nat := n\n"
    "@[implemented_by swapped] def original (n : Nat) : Nat := n + 1\n"
    "theorem original_is_succ (n : Nat) : original n = n + 1 := rfl"
)
FORBIDDEN = re.compile(
    r"^(axiom|opaque|noncomputable|unsafe|partial|implemented_by|@\[implemented_by|@\[extern|native_decide)"
)
REQUIRED_THEOREMS = (
    "reachable_open_safe reachable_open_armed reachable_no_fault update_fault_latch "
    "update_faults_monotone margin_fault_iff safe_to_open_iff saturating_incr_spec step_inv sense_inv"
).split()


sys.path.insert(0, str(ROOT / "scripts"))
from fault_controls import Anchor, gate


THEOREM_MUTATIONS = {
    'open_above_threshold': ('if s.arm_ticks >= ARM_TICKS && safe_to_open(s.pressure, s.threshold) {', 'if s.arm_ticks >= ARM_TICKS {'),
    'no_fault_latch': ('        if ev == .Reset {', '        if ev == .Reset || ev == .Tick {'),
    'arming_overflow': ('return min(ticks + 1, ARM_TICKS)', 'return min(ticks + 255, ARM_TICKS)'),
    'strict_compare': ('return i32(pressure) <= threshold', 'return i32(pressure) < threshold'),
    'unsaturated_counter': ('    if n == MAX_FAULTS {', '    if n == 0 {'),
    'wrapping_margin': ('@(raven_checked)\nheadroom_checked :: proc', 'headroom_checked :: proc'),
}


def run() -> None:
    ensure_lean_on_path()
    phases = phases_from("STAGE8_PHASES", "unit,check,build,diff,prove,negative,mutants", sys.argv[1:])

    def phase(name: str) -> bool:
        return name in phases

    with Harness("stage8") as h:
        d = h.dir
        # Compiled .olean files of the repository tree go to a per-run directory instead of the
        # shared .raven/olean, so concurrent runs cannot collide.
        main_olean = os.path.abspath(h.path("olean_main"))
        main_env = {"RAVEN_LEAN_OLEAN": main_olean}

        def expect_failure(pattern: str, argv: list[str], env: dict[str, str] | None = None) -> None:
            h.expect_failure(pattern, argv, env=env)

        def source_tree(name: str) -> None:
            """An isolated tree with the repository's proofs/ layout for `name`."""
            Path(d, name, "proofs", "extracted").mkdir(parents=True, exist_ok=True)
            Path(d, name, "olean").mkdir(parents=True, exist_ok=True)

        def mutate(name: str, old: str, new: str, *, extract=True) -> None:
            """Copy of the gate controller under dir/name/examples with `old` replaced by `new`
            (exactly once), and its re-extraction as dir/name/proofs/extracted/GateController.lean."""
            source_tree(name)
            Path(d, name, "examples").mkdir(parents=True, exist_ok=True)
            copytree(GATE, Path(d, name, "examples", "gate_controller"))
            f = Path(d, name, "examples", "gate_controller", "gate_controller.odin")
            try:
                replace_once(GATE_SRC, f, old, new)
            except Exception:
                fail(f"mutant {name} did not apply")
            if same_bytes(f, GATE_SRC):
                fail(f"mutant {name} did not change the source")
            if not extract:
                return
            tree = str(Path(d, name, "examples", "gate_controller"))
            with open(os.devnull, "wb") as devnull:
                h.run([RAVEN_IR, "check", tree], stdout=devnull)
            h.run(
                [RAVEN_IR, "extract-lean", tree, "-o", str(Path(d, name, "proofs", "extracted", "GateController.lean"))]
            )

        def error_theorems(log: str, proof: str) -> list[str]:
            res = subprocess.run(
                [sys.executable, "-I", "tests/lean_error_theorems.py", log, proof], capture_output=True, text=True
            )
            if res.returncode != 0:
                eprint(res.stderr)
                fail("lean_error_theorems failed")
            return res.stdout.splitlines()

        if phase("unit"):
            say("== unit tests: extraction, header hash, naming, fault classification, vectors ==")
            odin_unit_tests(h)

        if phase("check"):
            say("== the checked-in Lean extraction is current; tampering is rejected ==")
            h.run([RAVEN_IR, "check-lean", GATE, EXTRACTED])
            run_capture(h, [RAVEN_IR, "extract-lean", GATE], h.path("again.lean"))
            if not same_bytes(h.path("again.lean"), EXTRACTED):
                fail("extraction is not deterministic or not current")
            # a hand edit of the definitions (here: the sensor fault limit)
            try:
                replace_once(
                    EXTRACTED,
                    h.path("edited.lean"),
                    "def SENSOR_FAULT : UInt16 := (65000 : UInt16)",
                    "def SENSOR_FAULT : UInt16 := (65001 : UInt16)",
                )
            except Exception:
                fail("edit did not apply")
            expect_failure("edited by hand", [RAVEN_IR, "check-lean", GATE, h.path("edited.lean")])
            # a hand edit of the provenance header: the body is intact, the text is not the extraction
            Path(h.path("header.lean")).write_text(
                "".join(
                    re.sub(r"^(-- source-file: (.*) sha256=.)", r"\g<1>0", line, count=1)
                    for line in read_text(EXTRACTED).splitlines(keepends=True)
                ),
                encoding="utf-8",
            )
            if same_bytes(h.path("header.lean"), EXTRACTED):
                fail("header edit did not apply")
            expect_failure("stale", [RAVEN_IR, "check-lean", GATE, h.path("header.lean")])
            # a file that was never extracted
            Path(h.path("foreign.lean")).write_text("namespace GateController\nend GateController\n", encoding="utf-8")
            expect_failure(
                "not a raven-ir Lean extraction", [RAVEN_IR, "check-lean", GATE, h.path("foreign.lean")]
            )
            # the Odin source changed after the extraction
            mutate("stale", "return i32(pressure) <= threshold", "return i32(pressure) < threshold", extract=False)
            expect_failure(
                "stale", [RAVEN_IR, "check-lean", f"{d}/stale/examples/gate_controller", EXTRACTED]
            )
            if not h.log_matches("first difference"):
                fail("stale check should show the first differing line")
            # unsupported Odin never reaches Lean
            expect_failure(
                r"error\[E_LOOP\]",
                [RAVEN_IR, "extract-lean", "tests/ir_corpus/invalid/effects_loops.odin"],
                env={"RAVEN_IR_NO_ODIN_CHECK": "1"},
            )

        if phase("build"):
            say("== the extraction compiles (warnings are errors) and its definitions pass the audit ==")
            h.run([RAVEN_LEAN, "olean", EXTRACTED], env=main_env)
            if not Path(main_olean, "proofs", "extracted", "GateController.olean").is_file():
                fail("no .olean for the extraction")

        if phase("diff"):
            say("== differential: real Lean on the extraction vs the IR evaluator ==")
            absroot = str(ROOT)

            def vector_check(name: str, src: str, count: int) -> None:
                source_tree(f"vec_{name}")
                root = f"{d}/vec_{name}"
                h.run([RAVEN_IR, "extract-lean", src, "--module", "Corpus", "-o", f"{root}/proofs/extracted/Corpus.lean"])
                env = {"RAVEN_LEAN_SRC": root, "RAVEN_LEAN_OLEAN": f"{root}/olean"}
                if run_both_to(h, [RAVEN_LEAN, "olean", f"{root}/proofs/extracted/Corpus.lean"], f"{root}/build.log", env) != 0:
                    eprint(read_text(f"{root}/build.log"))
                    fail(f"{name}: the extraction does not compile")
                h.run([RAVEN_IR, "lean-vectors", "--count", str(count), src, "--module", "Corpus", "-o", f"{root}/vectors.lean"])
                code = run_both_to(
                    h, ["lean", f"{root}/vectors.lean"], f"{root}/vectors.log", {"LEAN_PATH": f"{absroot}/{root}/olean"}
                )
                if code != 0:
                    eprint("\n".join(read_text(f"{root}/vectors.log").splitlines()[:40]))
                    fail(f"{name}: extracted Lean disagrees with the IR evaluator")
                guards = sum(1 for ln in read_text(f"{root}/vectors.lean").splitlines() if ln.startswith("#guard"))
                say(f"{name}: {guards} vectors")

            vector_check("gate_controller", GATE, 40)
            vector_check("lamp_timer", "examples/lamp_timer", 40)
            for src in sorted(Path("tests/ir_corpus/valid").glob("*")):
                name = src.name[: -len(".odin")] if src.name.endswith(".odin") else src.name
                vector_check(name, str(src), 24)
            # the vectors really exercise faults, bit operations and shifts
            if sum(1 for ln in read_text(f"{d}/vec_division_shifts/vectors.lean").splitlines() if "isNone" in ln) == 0:
                fail("no fault vectors for division_shifts")
            scalars = read_text(f"{d}/vec_scalars/proofs/extracted/Corpus.lean")
            if not any("&&&" in ln or "^^^" in ln for ln in scalars.splitlines()):
                fail("no bit operations extracted for scalars")
            if "raven_shr_" not in read_text(f"{d}/vec_division_shifts/proofs/extracted/Corpus.lean"):
                fail("no shifts extracted for division_shifts")

            def tamper(name: str, old: str, new: str) -> None:
                """A bug in a primitive of the extraction is found by the same vectors."""
                root = f"{d}/vec_{name}"
                t = f"{d}/tamper_{name}"
                Path(t, "proofs", "extracted").mkdir(parents=True, exist_ok=True)
                Path(t, "olean").mkdir(parents=True, exist_ok=True)
                try:
                    replace_once(f"{root}/proofs/extracted/Corpus.lean", f"{t}/proofs/extracted/Corpus.lean", old, new)
                except Exception:
                    fail(f"tamper {name} did not apply")
                code = subprocess.run(
                    [RAVEN_LEAN, "olean", f"{t}/proofs/extracted/Corpus.lean"],
                    env=_env({"RAVEN_LEAN_SRC": t, "RAVEN_LEAN_OLEAN": f"{t}/olean"}),
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                ).returncode
                if code != 0:
                    fail(f"tamper {name} does not compile")
                shutil.copyfile(f"{root}/vectors.lean", f"{t}/vectors.lean")
                expect_failure(
                    "did not evaluate to true|Expression",
                    ["lean", f"{t}/vectors.lean"],
                    env={"LEAN_PATH": f"{absroot}/{t}/olean"},
                )

            tamper(
                "overflow_modes",
                "def raven_add_u8 (a b : UInt8) : Option UInt8 := if a.toNat + b.toNat < 256",
                "def raven_add_u8 (a b : UInt8) : Option UInt8 := if a.toNat + b.toNat < 255",
            )
            tamper(
                "division_shifts",
                "def raven_shr_raw_i64 (a : Int64) (n : Int) : Int64 := raven_ofint_i64 (a.toInt / 2 ^ n.toNat)",
                "def raven_shr_raw_i64 (a : Int64) (n : Int) : Int64 := raven_ofint_i64 (a.toInt / 2 ^ n.toNat + 1)",
            )
            # truncating division turned into floor division: only operands of different sign tell them apart
            tamper(
                "division_shifts",
                "some (raven_ofint_i32 (Int.tdiv a.toInt b.toInt))",
                "some (raven_ofint_i32 (Int.fdiv a.toInt b.toInt))",
            )
            say("tampered primitives are detected")

        proofs_text = read_text(PROOFS)
        theorem_count = sum(1 for ln in proofs_text.splitlines() if ln.startswith("theorem"))

        if phase("prove"):
            say("== universal proofs over the extracted definitions; pure-kernel axiom audit ==")
            h.run([RAVEN_LEAN, "prove", PROOFS], env=main_env)
            for theorem in REQUIRED_THEOREMS:
                if not any(ln.startswith(f"theorem {theorem}") for ln in proofs_text.splitlines()):
                    fail(f"missing theorem {theorem}")
            # the statements are about the extracted code, not about a replica
            if not any(ln.startswith("import proofs.extracted.GateController") for ln in proofs_text.splitlines()):
                fail("the proofs do not import the extraction")
            for ln in proofs_text.splitlines():
                if FORBIDDEN.match(ln):
                    print(ln, flush=True)
                    fail("the proof file uses a construct the audit forbids")
            say(f"theorems in the proof file: {theorem_count}")

        def proof_variant(name: str, text: str) -> str:
            """A copy of the proof file with `text` appended."""
            Path(d, "neg").mkdir(exist_ok=True)
            path = f"{d}/neg/{name}.lean"
            Path(path).write_text(proofs_text + f"\n{text}\n", encoding="utf-8")
            return path

        if phase("negative"):
            say("== unfinished, axiomatic, false and untrusted proofs fail closed ==")
            expect_failure("sorry", [RAVEN_LEAN, "prove", proof_variant("sorry", SORRY_THEOREM)], env=main_env)
            expect_failure(
                "custom axiom|gate_is_always_safe", [RAVEN_LEAN, "prove", proof_variant("axiom", AXIOM_THEOREM)], env=main_env
            )
            false_path = proof_variant("false", FALSE_THEOREM)
            expect_failure("error", [RAVEN_LEAN, "prove", false_path], env=main_env)
            failed = error_theorems(h.log, false_path)
            if "sensor_always_safe" not in failed:
                fail("the false theorem was not the failing declaration")
            if len(failed) != 1:
                fail(f"the false theorem broke other declarations: {' '.join(failed)}")
            expect_failure(
                r"native_decide.*is a custom axiom|ofReduceBool",
                [RAVEN_LEAN, "prove", proof_variant("native", NATIVE_THEOREM)],
                env=main_env,
            )
            expect_failure(
                "implemented_by", [RAVEN_LEAN, "prove", proof_variant("implemented", IMPLEMENTED)], env=main_env
            )
            # a file that proves nothing is not a proof of anything
            Path(d, "neg").mkdir(exist_ok=True)
            Path(d, "neg", "definitions_only.lean").write_text(
                "import proofs.extracted.GateController\nopen GateController\ndef nothing_is_proved : Nat := 0\n",
                encoding="utf-8",
            )
            expect_failure(
                "declares no theorems", [RAVEN_LEAN, "audit", f"{d}/neg/definitions_only.lean"], env=main_env
            )
            # a hand-edited extraction is not the extraction of the Odin source (the proofs would be about other code)
            replace_once(
                EXTRACTED,
                h.path("edited.lean"),
                "def SENSOR_FAULT : UInt16 := (65000 : UInt16)",
                "def SENSOR_FAULT : UInt16 := (65001 : UInt16)",
            )
            expect_failure("edited by hand", [RAVEN_IR, "check-lean", GATE, h.path("edited.lean")])
            # an extraction containing `sorry` (a definition proved by nothing) is refused by the definition audit
            source_tree("sorried")
            Path(d, "sorried", "proofs", "extracted", "GateController.lean").write_text(
                read_text(EXTRACTED) + "theorem planted : False := sorry\n", encoding="utf-8"
            )
            expect_failure(
                "sorry|axioms",
                [RAVEN_LEAN, "prove", PROOFS],
                env={"RAVEN_LEAN_SRC": f"{d}/sorried", "RAVEN_LEAN_OLEAN": f"{d}/sorried/olean"},
            )
            say("negative gates ok")

        def theorem_controls():
            say("== re-extracted Odin mutants break the unchanged proofs ==")

            def mutant_breaks(name: str, theorem: str) -> None:
                expect_failure(
                    "error",
                    [RAVEN_LEAN, "prove", PROOFS],
                    env={"RAVEN_LEAN_SRC": f"{d}/{name}", "RAVEN_LEAN_OLEAN": f"{d}/{name}/olean"},
                )
                failed = error_theorems(h.log, PROOFS)
                Path(h.path(f"{name}.failed")).write_text("".join(f"{t}\n" for t in failed), encoding="utf-8")
                if theorem not in failed:
                    eprint("\n".join(failed))
                    fail(f"{name} did not break {theorem}")
                say(f"{name}: breaks {theorem} ({len(failed)} of {theorem_count} declarations fail: {' '.join(failed)} )")

            # the clean extraction is accepted by the same command (the mutants differ only in the Odin source)
            if not phase("prove"):
                with open(os.devnull, "wb") as devnull:
                    h.run([RAVEN_LEAN, "prove", PROOFS], env=main_env, stdout=devnull)
            for name, theorem in (
                ("open_above_threshold", "step_inv"), ("no_fault_latch", "step_fault_latch"),
                ("arming_overflow", "next_arm_ticks_ok"), ("strict_compare", "safe_to_open_iff"),
                ("unsaturated_counter", "saturating_incr_spec"), ("wrapping_margin", "headroom_checked_fault"),
            ):
                mutate(name, *THEOREM_MUTATIONS[name])
                mutant_breaks(name, theorem)

        if phase("mutants"):
            if sys.argv[1:] and "mutants" in sys.argv[1:]:
                theorem_controls()
            else:
                anchors = [Anchor(name, str(GATE_SRC), old) for name, (old, _) in THEOREM_MUTATIONS.items()]
                # A clean proof also supplies a baseline when a phase is selected independently.
                if not phase("prove"):
                    h.run([RAVEN_LEAN, "prove", PROOFS], env=main_env)
                gate("test:extract-lean", 1, anchors, theorem_controls, root=ROOT)


def _env(extra: dict[str, str]) -> dict[str, str]:
    from _port_base_common import base_env

    return base_env(extra)


if __name__ == "__main__":
    main(run, "stage 8")
