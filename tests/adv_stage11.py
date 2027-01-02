"""Python port of tests/adv_stage11.sh.

Advanced stage 11: loops with early exits, bounds, decreasing measures, invariants,
well-founded recursion and meaningful errors.
Run from the repository root: mise exec -- python tests/adv_stage11.py
Phases (ADV_PHASES, default all): unit,cli,core,golden,json,bounds,negative,mutants,native
"""

from __future__ import annotations

import os
import shutil
import sys
from pathlib import Path

from _port_advanced_common import (
    ADV, PKG, Adv, Harness, count_lines, fail, grep, has_line, must, phases, raven, read_text,
    run_main, same_bytes, say, sed_delete_write, sed_write, sed_write_re, status,
)

NAMES = ["unit", "cli", "core", "golden", "json", "bounds", "negative", "mutants", "native"]
VALID = [
    f"{PKG}/03_loop_static_range",
    f"{PKG}/04_loop_while_decreases",
    f"{PKG}/05_recursion_bounded",
    f"{PKG}/06_recursion_unbounded",
    "tests/adv_corpus/stage11/valid/loops",
]
GOLDEN = "tests/adv_corpus/stage11/golden"


def run() -> None:
    want = phases(NAMES)
    with Harness("adv11") as h:
        a = Adv(h)
        if "unit" in want:
            say("== unit tests: IR evaluator vs native Odin (invariants checked natively), faults, mutants ==")
            a.unit_tests("adv_test", runtime_checks=True)

        if "cli" in want:
            say("== CLI: real odin check, then the advanced fragment ==")
            a.cli_check(VALID, raven("raven-ir"))

        if "core" in want:
            say("== the core fragment still rejects these sources (earlier backends are unaffected) ==")
            a.core_rejects(
                [f"{PKG}/03_loop_static_range", f"{PKG}/05_recursion_bounded", "tests/adv_corpus/stage11/valid/loops"],
                r"error\[E_(LOOP|IMPORT|BRANCH|RECURSION|ARRAY)\]",
            )

        if "golden" in want:
            say("== golden IR snapshots and determinism ==")
            a.golden(VALID, GOLDEN)

        if "json" in want:
            say("== explicit loop state and bounds in the JSON ==")
            g03 = f"{GOLDEN}/03_loop_static_range.json"
            g04 = f"{GOLDEN}/04_loop_while_decreases.json"
            g05 = f"{GOLDEN}/05_recursion_bounded.json"
            g06 = f"{GOLDEN}/06_recursion_unbounded.json"
            if count_lines(g03, r'"static_trips": 8') != 3:
                fail("03: three static range loops with 8 trips")
            if not grep(g03, r'"has_break": true'):
                fail("03: sum_until records its break")
            if not grep(g03, r'"has_return": true'):
                fail("03: first_gt records its return")
            if not grep(g04, r'"bound": 10'):
                fail("04: bound 10")
            if not grep(g04, r'"bound": 2'):
                fail("04: bound 2")
            if not grep(g05, r'"recursive": true'):
                fail("05: recursive procedures are marked")
            if count_lines(g05, r'"scc": 1') != 2:
                fail("05: is_even / is_odd share one group")
            if not grep(g06, r'"recursive": true'):
                fail("06: recursive")
            if grep(g06, r'"bound"'):
                fail("06 must not carry a bound")

        if "bounds" in want:
            say("== bounds: which loops and recursions carry no explicit finite bound ==")
            ir, b = a.ir(), a.p("b.txt")
            for p in ["03_loop_static_range", "04_loop_while_decreases", "05_recursion_bounded"]:
                must([ir, "bounds", ADV, f"{PKG}/{p}"], stdout=b)
                if not has_line(b, "0 unbounded"):
                    sys.stderr.write(read_text(b))
                    fail(f"{p} should have no unbounded loop or recursion")
            must([ir, "bounds", ADV, f"{PKG}/06_recursion_unbounded"], stdout=b)
            if not grep(b, r"unbounded recursive procedure in gcd_unbounded"):
                sys.stderr.write(read_text(b))
                fail("06: gcd_unbounded must be reported")
            if not has_line(b, "1 unbounded"):
                fail("06: exactly one unbounded")

        if "negative" in want:
            say("== negative corpus: exact code and position, valid Odin where intended ==")
            files = sorted(str(p) for p in Path("tests/adv_corpus/stage11/invalid").glob("*.odin"))
            a.negative_corpus(files, 4, 20, empty_msg=True)

        if "mutants" in want:
            say("== source mutants of the native corpus packages ==")
            ir, err = a.ir(), a.p("err")
            for n in ["m03", "m04", "m05", "m06"]:
                os.makedirs(a.p(n), exist_ok=True)
            # the packages themselves stay untouched; only copies are mutated
            src06 = f"{PKG}/06_recursion_unbounded/recursion_unbounded.odin"
            dst06 = a.p("m06/recursion_unbounded.odin")
            sed_write(src06, dst06, "    spec.decreases(b)", "")
            if same_bytes(src06, dst06):
                fail("mutation did not apply")
            a.must_reject(a.p("m06"), r"recursion_unbounded.odin:[0-9]+:[0-9]+: error\[E_RECURSION_NO_MEASURE\]",
                          "missing-measure diagnostic", "recursion without a measure accepted")

            src04 = f"{PKG}/04_loop_while_decreases/loop_while_decreases.odin"
            dst04 = a.p("m04/loop_while_decreases.odin")
            sed_delete_write(src04, dst04, [r"spec.decreases\(hi - lo\)", r"spec.bound\(10\)", r"spec.bound\(2\)"])
            if same_bytes(src04, dst04):
                fail("mutation did not apply")
            a.must_reject(a.p("m04"), r"error\[E_LOOP_NO_TERMINATION\]",
                          "unmeasured loop diagnostic", "loop without measure and bound accepted")

            src03 = f"{PKG}/03_loop_static_range/loop_static_range.odin"
            dst03 = a.p("m03/loop_static_range.odin")
            sed_write(src03, dst03, "for i in u32(0) ..< N {", "for i in 0 ..< 8 {")
            if same_bytes(src03, dst03):
                fail("mutation did not apply")
            a.must_reject(a.p("m03"), r"error\[E_TYPE_MISMATCH\]",
                          "mixed int and u32 diagnostic", "mixed int and u32 range accepted")
            sed_write_re(src03, dst03, r"            break$", "            break outer")
            if same_bytes(src03, dst03):
                fail("break mutation did not apply")
            a.must_reject(a.p("m03"), r"error\[E_BRANCH_LABEL\]",
                          "labeled break diagnostic", "labeled break accepted")

            # changes that keep the program valid must change the IR
            src05 = f"{PKG}/05_recursion_bounded/recursion_bounded.odin"
            dst05 = a.p("m05/recursion_bounded.odin")
            shutil.copyfile(src05, dst05)
            base = a.p("m05.base.json")
            a.dump(a.p("m05"), base)
            sed_write(src05, dst05, "spec.bound(32)", "spec.bound(31)")
            must([ir, "check", ADV, a.p("m05")], stdout=os.devnull)
            a.dump(a.p("m05"), a.p("m05.mut.json"))
            if same_bytes(base, a.p("m05.mut.json")):
                fail("bound mutant produced the same IR")
            # (original: `cmp -s base golden && true`, a no-op)
            sed_write(src05, dst05, "spec.bound(16)", "spec.bound(15)")
            a.dump(a.p("m05"), a.p("m05.mut2.json"))
            if same_bytes(base, a.p("m05.mut2.json")):
                fail("group bound mutant produced the same IR")

        if "native" in want:
            say("== native parity corpus is untouched and still passes ==")
            a.native_check()


if __name__ == "__main__":
    run_main(run, "adv stage 11 ok")
