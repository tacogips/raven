"""Python port of tests/adv_stage13.sh.

Advanced stage 13: references, lvalues, sound disjointness and borrowed write-back.
Run from the repository root: mise exec -- python tests/adv_stage13.py
Phases (ADV_PHASES, default all): unit,cli,core,golden,json,negative,mutants,native
"""

from __future__ import annotations

import os
import shutil
import sys
from pathlib import Path

from _port_advanced_common import (
    ADV, PKG, Adv, Harness, fail, grep, must, phases, read_text, run_main, same_bytes, say,
    sed_write, status,
)

NAMES = ["unit", "cli", "core", "golden", "json", "negative", "mutants", "native"]
VALID = [
    f"{PKG}/08_borrows_disjoint",
    f"{PKG}/09_borrowed_writeback",
    f"{PKG}/10_ring_scheduler",
    "tests/adv_corpus/stage13/valid/borrows",
]
GOLDEN = "tests/adv_corpus/stage13/golden"


def run() -> None:
    want = phases(NAMES)
    with Harness("adv13") as h:
        a = Adv(h)
        if "unit" in want:
            say("== unit tests: IR evaluator vs native Odin, borrows, write-back, rollback, rejections, mutants ==")
            a.unit_tests("adv_test", runtime_checks=True)

        if "cli" in want:
            say("== CLI: real odin check, then the advanced fragment ==")
            a.cli_check(VALID, a.ir())  # the original runs the final multi-package check with $IR

        if "core" in want:
            say("== the core fragment still rejects pointer parameters (earlier backends are unaffected) ==")
            a.core_rejects(VALID, None, forbid=r"E_BORROW_|E_ALIAS_OVERLAP")

        if "golden" in want:
            say("== golden IR snapshots and determinism ==")
            a.golden(VALID, GOLDEN)

        if "json" in want:
            say("== borrow structure in the JSON ==")
            g8 = f"{GOLDEN}/08_borrows_disjoint.json"
            g9 = f"{GOLDEN}/09_borrowed_writeback.json"
            g10 = f"{GOLDEN}/10_ring_scheduler.json"
            if not grep(g8, r'"stmt": "borrow_call"'):
                fail("08: borrow_call missing")
            if not grep(g8, r'"Mut_Ptr"'):
                fail("08: Mut_Ptr mode missing")
            if not grep(g9, r'"stmt": "borrow_writeback"'):
                fail("09: borrow_writeback missing")
            if not grep(g9, r'"borrows"'):
                fail("09: borrows table missing")
            if not grep(g10, r'"stmt": "borrow_writeback"'):
                fail("10: borrow_writeback missing")
            # no raw pointers, address-of or aliases survive in the IR
            for g in (g8, g9, g10):
                if grep(g, r'"(addr|address_of|deref|pointer)"'):
                    fail("a raw pointer construct leaked into the IR")
            # earlier snapshots are untouched: they have no borrow nodes
            olds = []
            for stage in ("stage12", "stage11", "stage10"):
                olds += sorted(Path(f"tests/adv_corpus/{stage}/golden").glob("*.json"))
            for old in olds:
                if grep(old, r'"stmt": "borrow_|"borrows"'):
                    fail(f"{old} gained borrow nodes")

        if "negative" in want:
            say("== negative corpus: exact code and position, valid Odin where intended ==")
            files = sorted(str(p) for p in Path("tests/adv_corpus/stage13/invalid").glob("*.odin"))
            a.negative_corpus(files, 5, 30, empty_msg=True)

        if "mutants" in want:
            say("== source mutants of corpus 08/09/10 ==")
            ir, err = a.ir(), a.p("err")
            m = a.p("m")
            os.makedirs(m, exist_ok=True)

            def mutate(pkg: str, name: str, old: str, new: str, code: str) -> None:
                # package file from to expected-code (empty: must stay valid and change the IR)
                for entry in Path(m).iterdir():
                    shutil.rmtree(entry) if entry.is_dir() else entry.unlink()
                src = f"{PKG}/{pkg}/{name}.odin"
                dst = f"{m}/{name}.odin"
                sed_write(src, dst, old, new)
                if same_bytes(src, dst):
                    fail(f"mutation '{old}' did not apply")
                if code:
                    if status([ir, "check", ADV, m], stdout=os.devnull, stderr=err) == 0:
                        fail(f"mutant '{old}' accepted")
                    if not grep(err, rf"error\[{code}\]"):
                        sys.stderr.write(read_text(err))
                        fail(f"mutant '{old}': expected {code}")
                else:
                    if status([ir, "check", ADV, m], stdout=os.devnull) != 0:
                        fail(f"mutant '{old}' should stay valid")
                    a.dump(m, a.p("mut.json"))
                    a.dump(f"{PKG}/{pkg}", a.p("base.json"))
                    if same_bytes(a.p("base.json"), a.p("mut.json")):
                        fail(f"mutant '{old}' produced the same IR")

            mutate("08_borrows_disjoint", "borrows_disjoint", "if i != j {", "if i < 99 {", "E_ALIAS_OVERLAP")
            mutate("08_borrows_disjoint", "borrows_disjoint", "swap_u32(&s.a, &s.b)", "swap_u32(&s.a, &s.a)", "E_ALIAS_OVERLAP")
            mutate("08_borrows_disjoint", "borrows_disjoint", "s.arr[:mid], s.arr[mid:]", "s.arr[:mid], s.arr[1:]", "E_ALIAS_OVERLAP")
            mutate("08_borrows_disjoint", "borrows_disjoint", "s.arr[:mid], s.arr[mid:]", "s.arr[mid:], s.arr[:mid]", "")
            mutate("09_borrowed_writeback", "borrowed_writeback", "r := &s.right", "r := &s.left", "E_BORROW_CONFLICT")
            mutate("09_borrowed_writeback", "borrowed_writeback", "slot.hits > lim", "slot.hits >= lim", "")
            mutate("10_ring_scheduler", "ring_scheduler", "t.runs += policy.quantum", "t.runs += 1", "")

        if "native" in want:
            say("== native parity corpus is untouched and still passes ==")
            a.native_check()


if __name__ == "__main__":
    run_main(run, "adv stage 13 ok")
