"""Python port of tests/adv_stage12.sh.

Advanced stage 12: concrete monomorphization of parametric structs and polymorphic procedures.
Run from the repository root: mise exec -- python tests/adv_stage12.py
Phases (ADV_PHASES, default all): unit,cli,core,golden,provenance,negative,mutants,native
"""

from __future__ import annotations

import os
import shutil
import sys
from pathlib import Path

from _port_advanced_common import (
    ADV, PKG, Adv, Harness, fail, grep, must, phases, raven, read_text, run_main, same_bytes, say,
    sed_write, status, text_diff,
)

NAMES = ["unit", "cli", "core", "golden", "provenance", "negative", "mutants", "native"]
VALID = [f"{PKG}/07_generics_monomorph", "tests/adv_corpus/stage12/valid/generics"]
GOLDEN = "tests/adv_corpus/stage12/golden"


def run() -> None:
    want = phases(NAMES)
    with Harness("adv12") as h:
        a = Adv(h)
        if "unit" in want:
            say("== unit tests: IR evaluator vs native Odin, instances, faults, rejections, mutants ==")
            a.unit_tests("adv_test", runtime_checks=True)

        if "cli" in want:
            say("== CLI: real odin check, then the advanced fragment ==")
            a.cli_check(VALID, raven("raven-ir"))

        if "core" in want:
            say("== the core fragment still rejects generics (earlier backends are unaffected) ==")
            ir, err = a.ir(), a.p("err")
            for p in VALID:
                if status([ir, "check", p], stdout=os.devnull, stderr=err) == 0:
                    fail(f"{p}: accepted by the core fragment")
                if not grep(err, r"error\[E_POLYMORPHIC\]"):
                    sys.stderr.write(read_text(err))
                    fail(f"{p}: expected E_POLYMORPHIC from the core fragment")
                if grep(err, r"E_GENERIC|E_MONO"):
                    fail(f"{p}: stage 12 codes leaked into the core fragment")

        if "golden" in want:
            say("== golden IR snapshots and determinism ==")
            a.golden(VALID, GOLDEN)

        if "provenance" in want:
            say("== provenance and concrete names in the JSON ==")
            g = f"{GOLDEN}/07_generics_monomorph.json"
            for n in ["Bounded_Buf__u32__4", "Bounded_Buf__i16__3", "clamp_t__u32", "clamp_t__i16",
                      "buf_push__u32__4", "buf_push__i16__3", "buf_total__u32__4", "buf_total__i16__3"]:
                if not grep(g, f'"name": "{n}"'):
                    fail(f"07: missing concrete declaration {n}")
            if not grep(g, r'"generic_origin": "Bounded_Buf"'):
                fail("07: struct provenance")
            if not grep(g, r'"generic_origin": "buf_push"'):
                fail("07: procedure provenance")
            if grep(g, r'"name": "(clamp_t|buf_push|buf_total|Bounded_Buf)"'):
                fail("07: a generic leaked into the IR")
            if grep(g, r"\$|Poly"):
                fail("07: polymorphic syntax leaked into the IR")
            # the same source without generics has no provenance keys: earlier snapshots are untouched
            olds = sorted(Path("tests/adv_corpus/stage11/golden").glob("*.json")) + sorted(
                Path("tests/adv_corpus/stage10/golden").glob("*.json"))
            for old in olds:
                if grep(old, "generic_origin"):
                    fail(f"{old} gained provenance")

        if "negative" in want:
            say("== negative corpus: exact code and position, valid Odin where intended ==")
            files = sorted(str(p) for p in Path("tests/adv_corpus/stage12/invalid").glob("*.odin"))
            a.negative_corpus(files, 5, 25, empty_msg=True)
            # a body error inside an instance names the instance and the call site
            err = a.p("err")
            status([a.ir(), "check", ADV, "tests/adv_corpus/stage12/invalid/generic_bodies.odin"],
                   stdout=a.p("out"), stderr=err)  # `|| true`
            if "in instantiation of 'fixed_acc(u8)' at generic_bodies.odin:23:12" not in read_text(err):
                fail("instantiation note is missing")

        if "mutants" in want:
            say("== source mutants of corpus 07 ==")
            ir, err = a.ir(), a.p("err")
            m07 = a.p("m07")
            os.makedirs(m07, exist_ok=True)
            src07 = f"{PKG}/07_generics_monomorph/generics_monomorph.odin"
            dst07 = f"{m07}/generics_monomorph.odin"

            def mutate(old: str, new: str) -> None:
                sed_write(src07, dst07, old, new)
                if same_bytes(src07, dst07):
                    fail(f"mutation '{old}' did not apply")

            # wrong generic width: the accumulator no longer follows T
            mutate("acc: T = 0", "acc: u32 = 0")
            if status([ir, "check", ADV, m07], stdout=os.devnull, stderr=err) == 0:
                fail("width mutant accepted")
            if not grep(err, r"error\[E_TYPE_MISMATCH\].*in instantiation of .buf_total\(i16, 3\)."):
                sys.stderr.write(read_text(err))
                fail("width mutant: missing instance diagnostic")
            # the generic would go unverified
            sed_write(src07, dst07, "return clamp_t(x, lo, hi)", "return x")
            if status([ir, "check", ADV, m07], stdout=os.devnull, stderr=err) == 0:
                fail("unused clamp_t accepted")
            if not grep(err, r"error\[E_GENERIC_UNINSTANTIATED\]"):
                sys.stderr.write(read_text(err))
                fail("uninstantiated generic not reported")
            # valid changes must change the IR
            shutil.copyfile(src07, dst07)
            base = a.p("m07.base.json")
            a.dump(m07, base)
            golden07 = f"{GOLDEN}/07_generics_monomorph.json"
            if not same_bytes(base, golden07):
                sys.stderr.write(text_diff(golden07, base, 10))
                fail("07 copy differs from the golden (file name in spans?)")
            for old, new in [("Bounded_Buf(i16, 3)", "Bounded_Buf(i16, 4)"),
                             ("spec.bound(4)", "spec.bound(3)"),
                             ("b.count >= N", "b.count > N")]:
                mutate(old, new)
                must([ir, "check", ADV, m07], stdout=os.devnull)
                a.dump(m07, a.p("m07.mut.json"))
                if same_bytes(base, a.p("m07.mut.json")):
                    fail(f"mutant '{old}' produced the same IR")

        if "native" in want:
            say("== native parity corpus is untouched and still passes ==")
            a.native_check()


if __name__ == "__main__":
    run_main(run, "adv stage 12 ok")
