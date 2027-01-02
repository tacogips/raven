"""Python port of tests/adv_stage14.sh.

Advanced stage 14 (frontend/IR side): the unified native parity corpus and the 38 negative cases.
Run from the repository root: mise exec -- python tests/adv_stage14.py
  * tests/parity_native/run.py, odin test ir/adv_tests (writes .raven/adv14/NN_name.{ir,faults}),
    evaluator == reference model == native stdout, fault kinds, 38 negative cases, controls, repairs
Phases (ADV_PHASES, default all): native,unit,compare,controls,cli,negative,twin,repair
(compare/controls need the unit phase's .raven/adv14 output; cli..repair are independent.)
The Quint and Lean emitters are not part of this gate (they live in the main checkout).
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

from _port_advanced_common import (
    ADV, COLL, PARITY_DIR, PKG, Adv, Harness, ATTR, diagnostics, fail, grep, must, phases, python_ref,
    quiet, read_text, run_main, same_bytes, say, sed_write, status, text_diff, newlines, raven,
)

NAMES = ["native", "unit", "compare", "controls", "cli", "negative", "twin", "repair"]
NEG = "tests/adv_corpus/stage14/negative"

TWIN = """package twin

import "raven:spec"

S :: struct {
    arr: [4]u32,
    a:   u32,
}

swap_u32 :: proc(a, b: ^u32) {
    a^, b^ = b^, a^
}

guarded :: proc(s: ^S, i, j: u32) {
    if i != j {
        swap_u32(&s.arr[i], &s.arr[j])
    }
}

count :: proc(n: u32) -> u32 {
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        spec.bound(8)
        i += 1
    }
    return i
}

rec :: proc(n: u32) -> u32 {
    spec.decreases(n)
    spec.bound(8)
    if n == 0 {
        return 0
    }
    return rec(n - 1)
}

loc :: proc() -> u32 {
    a: [4]u32
    return u32(len(a))
}

pick :: proc(x, lo, hi: $T) -> T {
    if x < lo {
        return lo
    }
    if x > hi {
        return hi
    }
    return x
}

use_pick :: proc(x: u32) -> u32 {
    return pick(x, 1, 2)
}
"""

REPAIRS = [
    ("neg_array_zero_len", "[0]u32", "[1]u32"),
    ("neg_array_too_large", "[1000]u8", "[256]u8"),
    ("neg_array_inferred_len", "[?]u32", "[2]u32"),
    ("neg_loop_bound_zero", "spec.bound(0)", "spec.bound(4)"),
    ("neg_alias_const_idx", "swap_u32(&s.arr[1], &s.arr[1])", "swap_u32(&s.arr[1], &s.arr[2])"),
    ("neg_rec_no_measure", "return f(n - 1)", "return 0"),
    ("neg_loop_range_platform_int", "for i in uintptr(0) ..< 4", "for i in u32(0) ..< 4"),
    ("neg_array_eq", "a == b", "a[0] == b[0]"),
]


def run() -> None:
    want = phases(NAMES)
    with Harness("adv14") as h:
        a = Adv(h)
        d = h.dir
        ADV14 = a.p("adv14")
        nat = os.path.abspath(a.p("parity_native"))  # per-run instead of the shared .raven/parity_native
        packages = sorted(p for p in Path(PKG).iterdir() if p.is_dir())

        if "native" in want:
            say("== native parity corpus (odin check, runners vs reference.py, native traps, negative controls) ==")
            log = a.p("native.log")
            if status([sys.executable, f"{PARITY_DIR}/run.py"], stdout=log, merge=True,
                      env={"PARITY_NATIVE_OUT": nat}) != 0:
                sys.stderr.write(read_text(log))
                fail("tests/parity_native/run.py")
            lines = read_text(log).splitlines()
            if lines:
                print(lines[-1], flush=True)

        if "unit" in want:
            say("== unit tests: IR evaluator replays of all ten packages, sweeps, load of every package ==")
            for f in list(Path(ADV14).glob("*.ir")) + list(Path(ADV14).glob("*.faults")):
                f.unlink()
            a.unit_tests("adv_test14", runtime_checks=True)

        if "compare" in want:
            say("== evaluator output == independent reference model == native stdout ==")
            total = 0
            for p in packages:
                nn = p.name
                n = nn.split("_", 1)[0]
                ir_out = f"{ADV14}/{nn}.ir"
                if not Path(ir_out).is_file():
                    fail(f"{nn}: the evaluator output is missing")
                expected = a.p(f"{nn}.expected")
                python_ref(n, stdout=expected)
                if not same_bytes(expected, ir_out):
                    sys.stderr.write(text_diff(expected, ir_out))
                    fail(f"{nn}: IR evaluator != reference model")
                native_actual = f"{nat}/{nn}.actual"
                if not same_bytes(native_actual, ir_out):
                    sys.stderr.write(text_diff(native_actual, ir_out))
                    fail(f"{nn}: IR evaluator != native runner")
                raw = a.p(f"{nn}.faults.raw")
                python_ref(n, "--faults", stdout=raw)
                # awk '{print $1, $2, $3}'
                kinds = "".join(
                    " ".join((ln.split() + ["", "", ""])[:3]) + "\n" for ln in read_text(raw).splitlines()
                )
                fexp = a.p(f"{nn}.faults.expected")
                Path(fexp).write_text(kinds)
                if not same_bytes(fexp, f"{ADV14}/{nn}.faults"):
                    sys.stderr.write(text_diff(fexp, f"{ADV14}/{nn}.faults"))
                    fail(f"{nn}: fault kinds differ from the reference model")
                c = newlines(ir_out)
                f = newlines(f"{ADV14}/{nn}.faults")
                say(f"ok   {nn}: {c} vector lines, {f} fault vectors")
                total += c
            if total != 125:
                fail(f"too few in-domain vector lines compared ({total})")
            # every fault the corpus documents is exercised: 3+2+0+2+2+0+1+2+2+4
            total_faults = sum(newlines(f) for f in sorted(Path(ADV14).glob("*.faults")))
            if total_faults != 18:
                fail(f"expected 18 fault vectors, got {total_faults}")

        if "controls" in want:
            say("== negative controls of the differential gate ==")
            tampered = a.p("tampered.ir")
            sed_write_re_text(f"{ADV14}/01_fixed_arrays.ir", tampered, r"^get00 1$", "get00 2")
            if same_bytes(a.p("01_fixed_arrays.expected"), tampered):
                fail("tampered evaluator output not detected")
            tf = a.p("tampered.faults")
            sed_write(f"{ADV14}/08_borrows_disjoint.faults", tf, "Index_OOB", "Slice_OOB")
            if same_bytes(a.p("08_borrows_disjoint.faults.expected"), tf):
                fail("tampered fault kind not detected")
            say("ok   tampered output and tampered fault kind are detected")

        if "cli" in want:
            say("== CLI on the ten native packages: real odin check, then the advanced fragment ==")
            ir = a.ir()
            for p in packages:
                ps = str(p)
                a.odin_check(ps)
                if status([ir, "check", ADV, ps], stdout=os.devnull) != 0:
                    fail(f"{ps}: rejected by the advanced fragment")
                must([ir, "dump", ADV, ps], stdout=a.p("a.json"))
                must([ir, "dump", ADV, ps], stdout=a.p("b.json"))
                if not same_bytes(a.p("a.json"), a.p("b.json")):
                    fail(f"{ps}: JSON is not deterministic")
            say("ok   all ten packages accepted; JSON deterministic")

        if "negative" in want:
            say("== 38 negative cases: exact code and position ==")
            ir, err = a.ir(), a.p("err")
            manifest = sorted(
                ln for ln in read_text(f"{NEG}/MANIFEST").splitlines() if ln and not ln.startswith("#")
            )
            if len(manifest) != 38:
                fail("the manifest must list exactly 38 cases")
            if len(list(Path(NEG).glob("neg_*.odin"))) != 38:
                fail("expected exactly 38 neg_*.odin files")
            rejected = quint_only = 0
            for entry in manifest:
                parts = entry.split(None, 1)  # `read -r name want_code`
                name = parts[0]
                want_code = parts[1] if len(parts) > 1 else ""
                f = f"{NEG}/{name}.odin"
                if not Path(f).is_file():
                    fail(f"{f} is missing")
                src_lines = read_text(f).splitlines()
                want_odin = "fails" if any(ln.startswith("// odin-check: fails") for ln in src_lines) else "ok"
                have_odin = "ok" if quiet(["odin", "check", f, "-file", "-no-entry-point", *COLL, ATTR]) == 0 else "fails"
                if have_odin != want_odin:
                    fail(f"{f}: the real Odin compiler says '{have_odin}', header says '{want_odin}'")
                qo = [ln[len("// quint-only: "):] for ln in src_lines if ln.startswith("// quint-only: ")]
                if qo:
                    # accepted by the IR frontend; the Quint emitter must reject it because the termination
                    # argument has no explicit bound
                    if "\n".join(qo) != want_code:
                        fail(f"{f}: quint-only code differs from the manifest")
                    if status([ir, "check", ADV, f], stdout=os.devnull, stderr=err) != 0:
                        sys.stderr.write(read_text(err))
                        fail(f"{f}: the IR frontend must accept it")
                    q = a.p("q.json")
                    must([ir, "dump", ADV, f], stdout=q)
                    if not grep(q, r'"decreases"'):
                        fail(f"{f}: the IR has no decreases measure")
                    if grep(q, r'"bound"'):
                        fail(f"{f}: the IR unexpectedly has an explicit bound")
                    quint_only += 1
                    continue
                expects = [ln[len("// expect: "):] for ln in src_lines if ln.startswith("// expect: ")]
                got_expect = "\n".join(expects)
                # `echo "$x" | wc -l` counts 1 even for an empty value
                if (len(expects) if expects else 1) != 1:
                    fail(f"{f}: exactly one expectation expected")
                header_code = got_expect.split(" ", 1)[0]
                if header_code != want_code:
                    fail(f"{f}: header says {header_code}, the manifest says {want_code}")
                if status([ir, "check", ADV, f], stdout=a.p("out"), stderr=err) == 0:
                    fail(f"{f}: accepted")
                got = "\n".join(diagnostics(read_text(err)))
                if got != got_expect:
                    sys.stderr.write(f"--- expected: {got_expect}\n")
                    sys.stderr.write(read_text(err))
                    fail(f"{f}: diagnostics differ (a cascade or a wrong position)")
                if grep(err, r": error\[[A-Z_]+\]: *$"):
                    fail(f"{f}: empty diagnostic message")
                rejected += 1
            say(f"{rejected} cases rejected with an exact diagnostic, {quint_only} accepted by the frontend "
                f"and left to the Quint emitter (38 total)")
            if rejected + quint_only != 38:
                fail("not all 38 cases were checked")

        if "twin" in want:
            say("== a valid twin of every construct family is accepted ==")
            # the same shapes written correctly must pass, so the negative cases fail for the stated reason only
            os.makedirs(a.p("twin"), exist_ok=True)
            Path(a.p("twin/ok.odin")).write_text(TWIN)
            if status([a.ir(), "check", ADV, a.p("twin/ok.odin")], stdout=os.devnull) != 0:
                fail("the valid twin was rejected")
            say("ok   a valid twin using every construct family is accepted")

        if "repair" in want:
            say("== source mutants of the negative corpus: repairing a case must make it pass ==")
            ir, err = a.ir(), a.p("err")
            rep = a.p("rep.odin")
            for name, old, new in REPAIRS:
                sed_write(f"{NEG}/{name}.odin", rep, old, new)
                if same_bytes(f"{NEG}/{name}.odin", rep):
                    fail(f"repair of {name} did not apply")
                if status([ir, "check", ADV, rep], stdout=os.devnull, stderr=err) != 0:
                    sys.stderr.write(read_text(err))
                    fail(f"repaired {name} is still rejected")
            say("ok   8 repaired mutants are accepted")


def sed_write_re_text(src: str, dst: str, pattern: str, new: str) -> None:
    from _port_advanced_common import sed_write_re
    sed_write_re(src, dst, pattern, new)


if __name__ == "__main__":
    run_main(run, "adv stage 14 ok")
