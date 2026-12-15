"""Stage 7: executable Quint extracted from Odin through raven-ir.
  unit     odin test ir: determinism, header hash, name mangling, helper use, vectors
  check    the extraction is current (check-quint); edited / stale / foreign files are rejected
  diff     real Quint evaluates the extracted code of the gate controller and of every valid
           corpus package and agrees with the IR evaluator on boundary and random inputs
           (results and faults); tampered primitives are caught by the same vectors
  verify   quint typecheck + quint verify (Apalache, TLC) of the independent invariants,
           reachability witnesses, and re-extracted mutants that must violate a named invariant
  replay   real Quint traces replay against the compiled Odin package; native mutants are
           caught, shrunk to a minimal prefix and kept as regression traces

STAGE7_PHASES=unit,check,... runs a subset (default: all). RAVEN_UPDATE=1 rewrites the
checked-in regression traces. RAVEN_PY_SKIP_MODEL_CHECK=1 skips the Apalache/TLC part of
`verify` (the reachability witnesses still run when verify or replay is selected).

Run from the repository root: mise exec -- python tests/stage7_extract_quint.py
"""

from __future__ import annotations

import json
import os
import re
import shutil
import sys
from pathlib import Path

from _port_base_common import checker_endpoint, sed_first
from _port_extract_common import (
    ATTR,
    RAVEN_IR,
    RAVEN_QUINT,
    ROOT,
    SKIP_MODEL_CHECK,
    Harness,
    copytree,
    eprint,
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
EXTRACTED = "specs/extracted/gate_controller.qnt"
SPEC = "specs/gate_controller_spec.qnt"
INVARIANTS = "no_fault open_is_safe open_is_armed arm_bounded fault_latches faults_monotone state_in_range".split()


def run() -> None:
    phases = phases_from("STAGE7_PHASES", "unit,check,diff,verify,replay")

    def phase(name: str) -> bool:
        return name in phases

    with Harness("stage7") as h:
        d = h.dir

        def expect_failure(pattern: str, argv: list[str], env: dict[str, str] | None = None) -> None:
            h.expect_failure(pattern, argv, env=env)

        def mutate(name: str, old: str, new: str) -> None:
            """Copy of the gate controller tree under dir/name with `old` replaced by `new`
            (exactly once), its extraction, and the spec next to it."""
            root = Path(d) / name
            (root / "examples").mkdir(parents=True)
            (root / "specs" / "extracted").mkdir(parents=True)
            copytree(GATE, root / "examples" / "gate_controller")
            os.symlink(ROOT / "quint-odin", root / "quint-odin")
            shutil.copyfile(SPEC, root / "specs" / "gate_controller_spec.qnt")
            f = root / "examples" / "gate_controller" / "gate_controller.odin"
            try:
                replace_once(GATE_SRC, f, old, new)
            except Exception:
                fail(f"mutant {name} did not apply")
            if same_bytes(f, GATE_SRC):
                fail(f"mutant {name} did not change the source")
            h.run([RAVEN_IR, "check", str(root / "examples" / "gate_controller")], stdout=open(os.devnull, "wb"))
            h.run(
                [
                    RAVEN_IR,
                    "extract-quint",
                    str(root / "examples" / "gate_controller"),
                    "-o",
                    str(root / "specs" / "extracted" / "gate_controller.qnt"),
                ]
            )

        mutate("stale", "return i32(pressure) <= threshold", "return i32(pressure) < threshold")
        mutate(
            "open_above_threshold",
            "if s.arm_ticks >= ARM_TICKS && safe_to_open(s.pressure, s.threshold) {",
            "if s.arm_ticks >= ARM_TICKS {",
        )
        mutate("no_fault_latch", "        if ev == .Reset {", "        if ev == .Reset || ev == .Tick {")
        mutate("arming_overflow", "return min(ticks + 1, ARM_TICKS)", "return min(ticks + 255, ARM_TICKS)")

        if phase("unit"):
            say("== unit tests: extraction, header hash, mangling, vectors ==")
            odin_unit_tests(h)

        if phase("check"):
            say("== the checked-in extraction is current; tampering is rejected ==")
            h.run([RAVEN_IR, "check-quint", GATE, EXTRACTED])
            h.run(["quint", "typecheck", EXTRACTED])
            h.run(["quint", "typecheck", SPEC])
            run_capture(h, [RAVEN_IR, "extract-quint", GATE], h.path("again.qnt"))
            if not same_bytes(h.path("again.qnt"), EXTRACTED):
                fail("extraction is not deterministic or not current")
            extracted = read_text(EXTRACTED)
            # a hand edit of the model (here: the sensor fault limit)
            Path(h.path("edited.qnt")).write_text(
                sed_first(extracted, "pure val SENSOR_FAULT = 65000", "pure val SENSOR_FAULT = 65001"), encoding="utf-8"
            )
            if same_bytes(h.path("edited.qnt"), EXTRACTED):
                fail("edit did not apply")
            expect_failure("edited by hand", [RAVEN_IR, "check-quint", GATE, h.path("edited.qnt")])
            # a hand edit of the provenance header: the body is intact, the text is not the extraction
            Path(h.path("header.qnt")).write_text(
                "".join(
                    re.sub(r"^(// source-file: (.*) sha256=.)", r"\g<1>0", line, count=1)
                    for line in extracted.splitlines(keepends=True)
                ),
                encoding="utf-8",
            )
            if same_bytes(h.path("header.qnt"), EXTRACTED):
                fail("header edit did not apply")
            expect_failure("stale", [RAVEN_IR, "check-quint", GATE, h.path("header.qnt")])
            # a file that was never extracted
            Path(h.path("foreign.qnt")).write_text("module gate_controller {}\n", encoding="utf-8")
            expect_failure(
                "not a raven-ir Quint extraction", [RAVEN_IR, "check-quint", GATE, h.path("foreign.qnt")]
            )
            # the Odin source changed after the extraction
            expect_failure(
                "stale", [RAVEN_IR, "check-quint", f"{d}/stale/examples/gate_controller", EXTRACTED]
            )
            if not h.log_matches("first difference"):
                fail("stale check should show the first differing line")
            # unsupported Odin never reaches Quint
            expect_failure(
                r"error\[E_LOOP\]",
                [RAVEN_IR, "extract-quint", "tests/ir_corpus/invalid/effects_loops.odin"],
                env={"RAVEN_IR_NO_ODIN_CHECK": "1"},
            )

        if phase("diff"):
            say("== differential: real Quint on the extraction vs the IR evaluator ==")

            def vector_check(name: str, src: str, count: int) -> None:
                vec = Path(d) / "vec" / name
                vec.mkdir(parents=True, exist_ok=True)
                h.run([RAVEN_IR, "extract-quint", src, "--module", "corpus", "-o", str(vec / "corpus.qnt")])
                h.run(["quint", "typecheck", str(vec / "corpus.qnt")], stdout=open(os.devnull, "wb"))
                h.run(
                    [
                        RAVEN_IR,
                        "quint-vectors",
                        "--count",
                        str(count),
                        src,
                        "--module",
                        "corpus",
                        "-o",
                        str(vec / "corpus_vectors.qnt"),
                    ]
                )
                code = run_both_to(
                    h,
                    ["quint", "test", str(vec / "corpus_vectors.qnt"), "--main", "corpus_vectors", "--match", "vec_.*"],
                    vec / "test.log",
                )
                if code != 0:
                    eprint(read_text(vec / "test.log"))
                    fail(f"{name}: extracted Quint disagrees with the IR evaluator")
                passed = sum(1 for ln in read_text(vec / "test.log").splitlines() if " passed " in ln)
                checks = sum(
                    1
                    for ln in read_text(vec / "corpus_vectors.qnt").splitlines()
                    if ln.startswith("    and ") or re.match(r"    .*== ", ln)
                )
                say(f"{name}: {passed} vector groups, {checks} checks")

            vector_check("gate_controller", GATE, 40)
            vector_check("lamp_timer", "examples/lamp_timer", 40)
            for src in sorted(Path("tests/ir_corpus/valid").glob("*")):
                name = src.name[: -len(".odin")] if src.name.endswith(".odin") else src.name
                vector_check(name, str(src), 24)
            # the vectors really exercise faults, bit operations and shifts
            if sum(1 for ln in read_text(f"{d}/vec/division_shifts/corpus_vectors.qnt").splitlines() if "fault == true" in ln) == 0:
                fail("no fault vectors for division_shifts")
            if "bit_combine" not in read_text(f"{d}/vec/scalars/corpus.qnt"):
                fail("no bit operations extracted for scalars")
            if "shr_raw" not in read_text(f"{d}/vec/division_shifts/corpus.qnt"):
                fail("no shifts extracted for division_shifts")

            def tamper(name: str, old: str, new: str) -> None:
                """A bug in a primitive of the extraction is found by the same vectors."""
                t = Path(d) / "tamper" / name
                t.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(f"{d}/vec/{name}/corpus_vectors.qnt", t / "corpus_vectors.qnt")
                try:
                    replace_once(f"{d}/vec/{name}/corpus.qnt", t / "corpus.qnt", old, new)
                except Exception:
                    fail(f"tamper {name} did not apply")
                expect_failure(
                    "failed", ["quint", "test", str(t / "corpus_vectors.qnt"), "--main", "corpus_vectors", "--match", "vec_.*"]
                )

            tamper(
                "overflow_modes",
                "pure def wrap_u8(x: int): int = wrap_modulo(x, 256)",
                "pure def wrap_u8(x: int): int = wrap_modulo(x, 255)",
            )
            tamper(
                "division_shifts",
                "pure def div_trunc(a: int, b: int): int = if (b == 0) 0 else a / b",
                "pure def div_trunc(a: int, b: int): int = if (b == 0) 0 else a / b + 1",
            )
            say("tampered primitives are detected")

        traces = Path(d) / "traces"
        traces.mkdir(exist_ok=True)

        if phase("verify") and SKIP_MODEL_CHECK:
            say("== verify: Apalache/TLC skipped (RAVEN_PY_SKIP_MODEL_CHECK=1) ==")
        elif phase("verify"):
            say("== independent invariants (Apalache) ==")
            h.run(
                [
                    "quint",
                    "verify",
                    *checker_endpoint(),
                    SPEC,
                    "--main",
                    "gate_controller_spec",
                    "--invariants",
                    *INVARIANTS,
                    "--max-steps",
                    "6",
                    "--verbosity",
                    "1",
                ]
            )
            say("== mutants of the Odin source are re-extracted and must violate a named invariant ==")

            def verify_mutant(name: str, invariant: str) -> None:
                expect_failure(
                    f"❌ {invariant}",
                    [
                        "quint",
                        "verify",
                        *checker_endpoint(),
                        f"{d}/{name}/specs/gate_controller_spec.qnt",
                        "--main",
                        "gate_controller_spec",
                        "--invariants",
                        *INVARIANTS,
                        "--max-steps",
                        "6",
                        "--verbosity",
                        "1",
                    ],
                )
                say(f"{name}: counterexample against {invariant}")

            verify_mutant("open_above_threshold", "open_is_safe")
            verify_mutant("no_fault_latch", "fault_latches")
            verify_mutant("arming_overflow", "no_fault")

            say("== TLC: exhaustive check of the narrow-integer lamp timer, and its re-extracted mutant ==")
            h.run([RAVEN_IR, "check-quint", "examples/lamp_timer", "specs/extracted/lamp_timer.qnt"])
            h.run(["quint", "typecheck", "specs/lamp_timer_spec.qnt"])
            code = run_both_to(
                h,
                [
                    "quint",
                    "verify",
                    *checker_endpoint(),
                    "specs/lamp_timer_spec.qnt",
                    "--main",
                    "lamp_timer_spec",
                    "--backend",
                    "tlc",
                    "--invariant",
                    "safe",
                    "--verbosity",
                    "3",
                ],
                h.path("tlc.log"),
            )
            if code != 0:
                eprint(read_text(h.path("tlc.log")))
                fail("TLC rejects the lamp timer")
            for ln in read_text(h.path("tlc.log")).splitlines():
                if re.search(r"states generated, [0-9]+ distinct states found, 0 states left on queue", ln):
                    say(ln)
            lamp = Path(d) / "lamp"
            (lamp / "examples" / "lamp_timer").mkdir(parents=True)
            (lamp / "specs" / "extracted").mkdir(parents=True)
            replace_once(
                "examples/lamp_timer/lamp_timer.odin",
                lamp / "examples" / "lamp_timer" / "lamp_timer.odin",
                "s.left = COOL_TICKS",
                "s.left = 0",
            )
            shutil.copyfile("specs/lamp_timer_spec.qnt", lamp / "specs" / "lamp_timer_spec.qnt")
            h.run(
                [
                    RAVEN_IR,
                    "extract-quint",
                    str(lamp / "examples" / "lamp_timer"),
                    "-o",
                    str(lamp / "specs" / "extracted" / "lamp_timer.qnt"),
                ]
            )
            expect_failure(
                "found a counterexample",
                [
                    "quint",
                    "verify",
                    *checker_endpoint(),
                    str(lamp / "specs" / "lamp_timer_spec.qnt"),
                    "--main",
                    "lamp_timer_spec",
                    "--backend",
                    "tlc",
                    "--invariant",
                    "safe",
                    "--verbosity",
                    "1",
                ],
            )
            say("lamp timer mutant: TLC counterexample")
            # TLC has 32-bit integers: the gate controller (u32, i32) is out of its reach, which is why
            # it is checked with Apalache. If TLC ever accepts it this test says so and the docs change.
            expect_failure(
                "TLC can't handle a number this big",
                [
                    "quint",
                    "verify",
                    *checker_endpoint(),
                    SPEC,
                    "--main",
                    "gate_controller_spec",
                    "--backend",
                    "tlc",
                    "--invariant",
                    "safe",
                    "--max-steps",
                    "6",
                ],
            )
            say("the gate controller is rejected by TLC for integer width, as documented")

        def witness(invariant: str, prefix: str) -> None:
            """A run that violates it, i.e. proof that the state is reachable."""
            log = h.path("witness.log")
            code = run_both_to(
                h,
                [
                    "quint",
                    "run",
                    SPEC,
                    "--main",
                    "gate_controller_spec",
                    "--invariant",
                    invariant,
                    "--max-samples",
                    "40000",
                    "--n-traces",
                    "2",
                    "--max-steps",
                    "6",
                    "--seed",
                    "5",
                    "--backend",
                    "rust",
                    "--out-itf",
                    f"{traces}/{prefix}{{seq}}.itf.json",
                    "--verbosity",
                    "1",
                ],
                log,
            )
            if code == 0:
                eprint(read_text(log))
                fail(f"{invariant} holds: the states it excludes are unreachable, the harness is vacuous")
            if not re.search(invariant, read_text(log)):
                eprint(read_text(log))
                fail(f"{invariant}: no violation reported")

        if phase("verify") or phase("replay"):
            say("== reachability witnesses (the harness is not vacuous) ==")
            witness("never_open", "open_")
            witness("never_fault_mode", "fault_")
            witness("never_armed_unsafe", "armed_unsafe_")
            say("Open, Fault and a full unsafe arming period are all reachable")

        if phase("replay"):
            say("== native replay of real Quint traces on the compiled package ==")
            replay_bin = h.path("gate_replay")
            h.run(["odin", "build", f"{GATE}/replay", f"-out:{replay_bin}", ATTR])
            h.run([RAVEN_QUINT, "check-codegen", f"{GATE}/replay/raven.model.json"])
            h.run(
                [
                    "quint",
                    "run",
                    SPEC,
                    "--main",
                    "gate_controller_spec",
                    "--invariant",
                    "safe",
                    "--max-samples",
                    "300",
                    "--n-traces",
                    "300",
                    "--max-steps",
                    "8",
                    "--seed",
                    "11",
                    "--backend",
                    "rust",
                    "--out-itf",
                    f"{traces}/rand_{{seq}}.itf.json",
                    "--verbosity",
                    "1",
                ]
            )
            random_traces = sorted(str(p) for p in traces.glob("rand_*.itf.json"))
            witness_traces = [
                str(p)
                for pattern in ("open_*.itf.json", "fault_*.itf.json", "armed_unsafe_*.itf.json")
                for p in sorted(traces.glob(pattern))
            ]
            if not (len(random_traces) == 300 and len(witness_traces) >= 6):
                fail(f"incomplete trace sets ({len(random_traces)} random, {len(witness_traces)} witness)")
            h.run([replay_bin, *random_traces, *witness_traces])
            # the traces that matter for the safety properties really visit Open, Fault and a full unsafe arming
            # (trace 0 of a witness run is the violating trace; the others are ordinary samples)
            if '"Mode_Open"' not in read_text(traces / "open_0.itf.json"):
                fail("the open witness does not reach Open")
            if '"Mode_Fault"' not in read_text(traces / "fault_0.itf.json"):
                fail("the fault witness does not reach Fault")
            if '"Mode_Arming"' not in read_text(traces / "armed_unsafe_0.itf.json"):
                fail("the unsafe arming witness does not reach Arming")

            say("== native mutants are killed by the same traces, shrunk, and kept as regressions ==")
            all_traces = [*random_traces, *witness_traces]

            def native_mutant(name: str, pattern: str, regression: str) -> None:
                bin_ = h.path(f"gate_replay_{name}")
                h.run(["odin", "build", f"{d}/{name}/examples/gate_controller/replay", f"-out:{bin_}", ATTR])
                failing = h.first_failing(bin_, all_traces)
                if not failing:
                    fail(f"{name}: no trace killed the native mutant")
                expect_failure(pattern, [bin_, failing])
                print(h.log_text(), end="", flush=True)
                short = h.path(f"{name}.short.json")
                h.run([sys.executable, "-I", "quint-odin/shrink.py", failing, short, "--runner", bin_])
                expect_failure(pattern, [bin_, short])
                h.run([replay_bin, short])
                if os.environ.get("RAVEN_UPDATE") == "1":
                    shutil.copyfile(short, regression)
                if not Path(regression).is_file():
                    fail(f"missing regression trace {regression} (RAVEN_UPDATE=1 writes it)")
                expect_failure(pattern, [bin_, regression])
                h.run([replay_bin, regression])
                orig = len(json.loads(read_text(failing))["states"])
                shrunk = len(json.loads(read_text(short))["states"])
                say(f"{name}: shrunk {orig} -> {shrunk} states")
                if not shrunk <= orig:
                    fail(f"{name}: the shrunk trace is longer than the original")

            native_mutant("open_above_threshold", "field st.mode: expected", "tests/regression/gate_open_above_threshold.itf.json")
            native_mutant("no_fault_latch", "field st.mode: expected", "tests/regression/gate_no_fault_latch.itf.json")
            native_mutant("arming_overflow", "field st.arm_ticks: expected", "tests/regression/gate_arming_overflow.itf.json")


if __name__ == "__main__":
    main(run, "stage 7")
