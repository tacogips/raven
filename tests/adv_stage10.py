"""Python port of tests/adv_stage10.sh.

Advanced stage 10: fixed arrays, slices, nested updates, indexing, annotated loops.
Run from the repository root: mise exec -- python tests/adv_stage10.py
  * odin test ir/adv_tests, the CLI end to end (--fragment=advanced), golden IR snapshots
    (ADV_UPDATE=1 rewrites them), obligations, negative corpus, source mutants
Phases (ADV_PHASES, default all): unit,cli,core,golden,obligations,negative,mutants,native
"""

from __future__ import annotations

import shutil
from pathlib import Path

from _port_advanced_common import (
    ADV, PKG, Adv, Harness, count_lines, fail, grep, must, phases, raven, read_text, run_main,
    same_bytes, sed_write, status, say, eprint,
)
import os
import sys

NAMES = ["unit", "cli", "core", "golden", "obligations", "negative", "mutants", "native"]
FIXED = f"{PKG}/01_fixed_arrays"
SLICES = f"{PKG}/02_slices"
VALID = [FIXED, SLICES, "tests/adv_corpus/stage10/valid/arrays"]


def run() -> None:
    want = phases(NAMES)
    with Harness("adv10") as h:
        a = Adv(h)
        d = h.dir
        if "unit" in want:
            say("== unit tests: IR evaluator vs native Odin on the stage 10 corpora ==")
            a.unit_tests("adv_test", runtime_checks=False)

        if "cli" in want:
            say("== CLI: real odin check, then the advanced fragment ==")
            a.cli_check(VALID, raven("raven-ir"))

        if "core" in want:
            say("== the core fragment still rejects these sources (earlier backends are unaffected) ==")
            a.core_rejects([FIXED, "tests/adv_corpus/stage10/valid/arrays"],
                           r"error\[E_(ARRAY|IMPORT|SLICE)\]", what="unexpected core diagnostics")

        if "golden" in want:
            say("== golden IR snapshots and determinism ==")
            a.golden(VALID, "tests/adv_corpus/stage10/golden")

        if "obligations" in want:
            say("== obligations name the index, slice and len guards ==")
            ir = a.ir()
            ob01, ob02 = a.p("ob01.txt"), a.p("ob02.txt")
            must([ir, "obligations", ADV, FIXED], stdout=ob01)
            if count_lines(ob01, "Index_In_Bounds") != 8:
                sys.stderr.write(read_text(ob01))
                fail("01_fixed_arrays should carry 8 Index_In_Bounds obligations")
            must([ir, "obligations", ADV, SLICES], stdout=ob02)
            if count_lines(ob02, "Slice_In_Bounds") != 2:
                sys.stderr.write(read_text(ob02))
                fail("02_slices should carry 2 Slice_In_Bounds obligations")
            if count_lines(ob02, "Len_In_Range") != 2:
                sys.stderr.write(read_text(ob02))
                fail("02_slices should carry 2 Len_In_Range obligations")

        if "negative" in want:
            say("== negative corpus: exact code and position, valid Odin where intended ==")
            files = sorted(str(p) for p in Path("tests/adv_corpus/stage10/invalid").glob("*.odin"))
            a.negative_corpus(files, 7, 30, empty_msg=False)

        if "mutants" in want:
            say("== source mutants of the native corpus packages ==")
            ir, err = a.ir(), a.p("err")
            m01, m02 = a.p("m01"), a.p("m02")
            os.makedirs(m01, exist_ok=True)
            os.makedirs(m02, exist_ok=True)
            src01 = f"{FIXED}/fixed_arrays.odin"
            src02 = f"{SLICES}/slices.odin"
            # the packages themselves stay untouched; only copies are mutated
            shutil.copyfile(src01, f"{m01}/fixed_arrays.odin")
            a.dump(m01, a.p("m01.base.json"))
            if not sed_write(src01, f"{m01}/fixed_arrays.odin", "g.totals[r] += i32(d)", "g.totals[0] += i32(d)"):
                fail("mutation did not apply")
            must([ir, "check", ADV, m01], stdout=os.devnull)
            a.dump(m01, a.p("m01.mut.json"))
            if same_bytes(a.p("m01.base.json"), a.p("m01.mut.json")):
                fail("index mutant produced the same IR")
            sed_write(src01, f"{m01}/fixed_arrays.odin", "cells:  [2][3]i16,", "cells:  [2][?]i16,")
            if status([ir, "check", ADV, m01], stdout=os.devnull, stderr=err) == 0:
                fail("[?] length accepted")
            if not grep(err, r"fixed_arrays.odin:8:[0-9]+: error\[E_ARRAY_LEN\]"):
                sys.stderr.write(read_text(err))
                fail("[?] diagnostic")
            shutil.copyfile(src02, f"{m02}/slices.odin")
            sed_write(src02, f"{m02}/slices.odin", "n := u32(len(xs))", "n := len(xs)")
            if same_bytes(src02, f"{m02}/slices.odin"):
                fail("mutation did not apply")
            if status([ir, "check", ADV, m02], stdout=os.devnull, stderr=err) == 0:
                fail("mixed len comparison accepted")
            if not grep(err, r"error\[E_TYPE_MISMATCH\]"):
                sys.stderr.write(read_text(err))
                fail("mixed len comparison diagnostic")
            sed_write(src02, f"{m02}/slices.odin", "spec.decreases(n - i)", "spec.invariant(i <= n)")
            if status([ir, "check", ADV, m02], stdout=os.devnull, stderr=err) == 0:
                fail("loop without a measure accepted")
            if not grep(err, r"error\[E_LOOP_NO_TERMINATION\]"):
                sys.stderr.write(read_text(err))
                fail("unmeasured loop diagnostic")

        if "native" in want:
            say("== native parity corpus is untouched and still passes ==")
            a.native_check()



if __name__ == "__main__":
    run_main(run, "adv stage 10 ok")
