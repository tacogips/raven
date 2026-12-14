"""Stage 6: raven-ir, the source-located typed verification IR built from real Odin.
  * odin test ir: constructs, reference semantics vs the native compiler, gate controller
    differential, corpora with exact diagnostics, leak checks
  * the CLI end to end: real `odin check` first, then the fragment check
  * golden IR snapshots (RAVEN_IR_UPDATE=1 rewrites them) and determinism
  * negative corpus: exact CODE line:col for every unsupported construct
  * source mutants of the gate controller are noticed

Run from the repository root: mise exec -- python tests/stage6_ir.py
"""

from __future__ import annotations

import difflib
import os
import re
import shutil
import subprocess
from pathlib import Path

from _port_base_common import sed_first
from _port_extract_common import (
    ATTR,
    Harness,
    ROOT,
    eprint,
    fail,
    main,
    odin_unit_tests,
    raven,
    read_text,
    run_both_to,
    run_capture,
    same_bytes,
    say,
)

GATE = "examples/gate_controller"
GATE_SRC = f"{GATE}/gate_controller.odin"


def run() -> None:
    with Harness("stage6") as h:
        d = h.dir
        say("== unit tests: IR semantics vs native Odin, corpora, leaks ==")
        odin_unit_tests(h)

        say("== CLI: real odin check, then the verification fragment ==")
        ir = h.path("raven-ir")  # per-run build instead of the shared .raven/raven-ir
        h.run(["odin", "build", "ir/cmd", f"-out:{ir}", "-o:minimal", ATTR])
        valid = sorted(str(p) for p in Path("tests/ir_corpus/valid").glob("*"))
        # the native CLI, as bin/raven-ir was
        h.run([raven("raven-ir"), "check", GATE, *valid])
        h.run([raven("raven-ir"), "help"], stdout=subprocess.DEVNULL)

        def quiet_status(argv: list[str]) -> int:
            return subprocess.run(
                argv, env=_env(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
            ).returncode

        if quiet_status([ir, "bogus"]) == 0:
            fail("unknown command accepted")
        status = quiet_status([ir, "bogus"])
        if status != 2:
            fail(f"usage error should exit 2, got {status}")
        run_capture(h, [ir, "obligations", GATE], h.path("obligations.txt"))
        obligations = read_text(h.path("obligations.txt"))
        if len(obligations.splitlines()) != 3:
            fail("gate controller should carry 3 no_overflow obligations")
        if "No_Overflow" not in obligations:
            fail("missing No_Overflow obligation")
        run_capture(h, [ir, "obligations", "tests/ir_corpus/valid/division_shifts.odin"], h.path("div.txt"))
        if sum(1 for ln in read_text(h.path("div.txt")).splitlines() if "Div_Nonzero" in ln) != 3:
            fail("division_shifts should have 3 Div_Nonzero obligations")

        say("== golden IR snapshots and determinism ==")
        golden = Path("tests/ir_corpus/golden")
        golden.mkdir(parents=True, exist_ok=True)
        count = 0
        for src in [GATE, *valid]:
            name = Path(src).name
            if name.endswith(".odin"):
                name = name[: -len(".odin")]
            first, again = h.path(f"{name}.json"), h.path(f"{name}.again.json")
            run_capture(h, [ir, "dump", src], first)
            run_capture(h, [ir, "dump", src], again)
            if not same_bytes(first, again):
                fail(f"{name}: JSON is not deterministic")
            snap = golden / f"{name}.json"
            if os.environ.get("RAVEN_IR_UPDATE") == "1":
                shutil.copyfile(first, snap)
            if not snap.is_file():
                fail(f"missing golden {snap} (run with RAVEN_IR_UPDATE=1)")
            if not same_bytes(first, snap):
                diff = list(
                    difflib.unified_diff(
                        read_text(snap).splitlines(), read_text(first).splitlines(), lineterm=""
                    )
                )
                eprint("\n".join(diff[:30]))
                fail(f"{name}: IR differs from the golden snapshot")
            count += 1
        say(f"{count} snapshots identical")

        say("== negative corpus: exact code and position, valid Odin where intended ==")
        checked = diagnostics = 0
        err_rx = re.compile(r"^.*:([0-9]+):([0-9]+): error\[([A-Z_]+)\].*$")
        for f in sorted(str(p) for p in Path("tests/ir_corpus/invalid").glob("*.odin")):
            text = read_text(f)
            lines = text.splitlines()
            exp = sorted(ln[len("// expect: "):] for ln in lines if ln.startswith("// expect: "))
            if not exp:
                fail(f"{f} has no expectations")
            expected = "\n".join(exp)
            want_odin = "fails" if any(ln.startswith("// odin-check: fails") for ln in lines) else "ok"
            have_odin = "ok"
            if quiet_status(["odin", "check", f, "-file", "-no-entry-point", ATTR]) != 0:
                have_odin = "fails"
            if have_odin != want_odin:
                fail(f"{f}: the real Odin compiler says '{have_odin}', header says '{want_odin}'")
            res = subprocess.run([ir, "check", f], env=_env(), capture_output=True)
            if res.returncode == 0:
                fail(f"{f}: accepted")
            err = res.stderr.decode("utf-8", errors="replace")
            got_lines = []
            for ln in err.splitlines():
                if re.search(r": error\[", ln):
                    m = err_rx.match(ln)
                    got_lines.append(f"{m.group(3)} {m.group(1)}:{m.group(2)}" if m else ln)
            got = "\n".join(sorted(got_lines))
            if got != expected:
                eprint("--- expected")
                eprint(expected)
                eprint("--- got")
                eprint(got)
                eprint(err)
                fail(f"{f}: diagnostics differ")
            checked += 1
            diagnostics += len(expected.split("\n"))
        say(f"{checked} invalid files rejected with {diagnostics} exact diagnostics")
        if not (checked >= 20 and diagnostics >= 40):
            fail("negative corpus is too small")

        say("== every diagnostic is printed as file:line:col ==")
        res = subprocess.run(
            [ir, "check", "tests/ir_corpus/invalid/effects_loops.odin"], env=_env(), capture_output=True
        )
        err = res.stderr.decode("utf-8", errors="replace")
        if not re.search(r"^tests/ir_corpus/invalid/effects_loops.odin:5:5: error\[E_LOOP\]", err, re.MULTILINE):
            eprint(err)
            fail("diagnostic format")

        say("== source mutants of the gate controller ==")
        gate_dir = Path(h.path("gate"))
        gate_dir.mkdir()
        target = gate_dir / "gate_controller.odin"
        shutil.copyfile(GATE_SRC, target)
        run_capture(h, [ir, "dump", str(gate_dir)], h.path("base.json"))
        original = read_text(GATE_SRC)

        def write_mutant(old: str, new: str) -> None:
            target.write_text(sed_first(original, old, new), encoding="utf-8")

        def check_rejected(label: str, pattern: str, diag_label: str) -> None:
            res = subprocess.run([ir, "check", str(gate_dir)], env=_env(), capture_output=True)
            if res.returncode == 0:
                fail(f"{label} accepted")
            err = res.stderr.decode("utf-8", errors="replace")
            if not re.search(pattern, err):
                eprint(err)
                fail(diag_label)

        # semantic mutant: the IR must change (the extractors see a different program)
        write_mutant("return i32(pressure) <= threshold", "return i32(pressure) < threshold")
        if same_bytes(GATE_SRC, target):
            fail("mutation did not apply")
        h.run([ir, "check", str(gate_dir)], stdout=subprocess.DEVNULL)
        run_capture(h, [ir, "dump", str(gate_dir)], h.path("mutant.json"))
        if same_bytes(h.path("base.json"), h.path("mutant.json")):
            fail("mutant produced the same IR")
        mutant_hash = [ln for ln in read_text(h.path("mutant.json")).splitlines() if '"sha256"' in ln]
        base_hash = [ln for ln in read_text(h.path("base.json")).splitlines() if '"sha256"' in ln]
        if len(mutant_hash) != 1:
            fail("mutant JSON should carry exactly one sha256")
        if mutant_hash == base_hash:
            fail("source hash did not change")
        # unsupported-construct mutants: rejected at the exact position
        write_mutant("arm_ticks: u8,", "arm_ticks: int,")
        check_rejected("int field", r"gate_controller.odin:40:16: error\[E_PLATFORM_INT\]", "int field diagnostic")
        write_mutant("s.arm_ticks = next_arm_ticks(s.arm_ticks)", "for s.arm_ticks < 3 { s.arm_ticks += 1 }")
        check_rejected("loop", r"error\[E_LOOP\]", "loop diagnostic")
        write_mutant(
            "saturating_incr :: proc(n: u32) -> u32 {",
            "saturating_incr :: proc(n: u32) -> u32 {\n    if n == 0 { return saturating_incr(n + 1) }",
        )
        check_rejected("recursion", r"error\[E_RECURSION\]", "recursion diagnostic")


def _env() -> dict[str, str]:
    from _port_base_common import base_env

    return base_env()


if __name__ == "__main__":
    main(run, "stage 6")
