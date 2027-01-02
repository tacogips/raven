"""advanced Quint backend gate.

Run from the root: mise exec -- python tests/advanced_quint/run.py

  1. every native parity package is valid Odin (real `odin check`), extracts to Quint
     deterministically, is accepted by check-quint (a hand edit is rejected), typechecks with real
     `quint typecheck`, and its differential vectors pass under real Quint execution (`quint test`).
     Fault kinds are compared by name.
  2. extra Odin cases (loops_flow, slice_views) get the same treatment with --check-invariants.
  3. the native runners of packages 04 and 05 are built and run with real Odin; their printed
     results are asserted on the extracted Quint.
  4. fail closed: unbounded loops / recursion, bounds over the limit, unknown --quint-bound
     procedure, write-back that cannot be modelled.
  5. mutants of the sources are re-extracted and must fail the vectors of the original.
Outputs live under .raven/advq.* (private mkdtemp dir) and are removed afterwards (KEEP_ADVQ=1 keeps).

Differences from the shell original, all deliberate:
  * Scratch dir and built binary are private to the run (the original wrote the shared .raven/raven-ir).
  * The command under test is the native bin/raven-ir.
    The original's build of ir/cmd is kept; ADVQ_IR=built runs the gate against that built binary.
  * sed mutations are literal first-occurrence-per-line replacements; grep/awk are Python.
No TLC or Apalache is involved.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from _port_base_common import sed_first  # noqa: E402
from _port_extract_common import (  # noqa: E402
    ATTR,
    CMD_TIMEOUT,
    RAVEN_IR,
    Harness,
    base_env,
    eprint,
    fail,
    main,
    read_text,
    same_bytes,
    say,
)

ADV = "--fragment=advanced"
PK = "tests/parity_native/packages"
CASES = "tests/advanced_quint/cases"

NULL = "null"
INHERIT = "inherit"


def _stream(spec):
    if spec == NULL:
        return subprocess.DEVNULL, None
    if spec == INHERIT or spec is None:
        return None, None
    fh = open(spec, "wb")
    return fh, fh


def ex(argv: list[str], out=INHERIT, err=INHERIT, merge: bool = False) -> int:
    """Run argv with no shell. out/err: INHERIT, NULL or a file path. merge=True: stderr into stdout."""
    fo, co = _stream(out)
    if merge:
        fe, ce = subprocess.STDOUT, None
    else:
        fe, ce = _stream(err)
    try:
        return subprocess.run(argv, env=base_env(), stdout=fo, stderr=fe, timeout=CMD_TIMEOUT).returncode
    except subprocess.TimeoutExpired:
        fail(f"command timed out after {CMD_TIMEOUT}s: {' '.join(argv)}")
        raise
    finally:
        for c in (co, ce):
            if c:
                c.close()


def capture(argv: list[str]) -> str:
    return subprocess.run(
        argv, env=base_env(), capture_output=True, text=True, timeout=CMD_TIMEOUT
    ).stdout.strip()


def grep(pattern: str, path) -> bool:
    return re.search(pattern, read_text(path), re.MULTILINE) is not None


def grep_f(needle: str, path) -> bool:
    return needle in read_text(path)


def dirs_differ(a: Path, b: Path) -> bool:
    """diff -rq a b reports any difference."""

    def listing(root: Path) -> dict[str, Path]:
        return {str(p.relative_to(root)): p for p in sorted(root.rglob("*")) if p.is_file()}

    la, lb = listing(a), listing(b)
    if la.keys() != lb.keys():
        return True
    return any(la[k].read_bytes() != lb[k].read_bytes() for k in la)


def awk_fields(line: str) -> list[str]:
    return line.split()


class Gate:
    def __init__(self, h: Harness) -> None:
        self.h = h
        self.dir = Path(h.dir).resolve(strict=True)
        self.ir = RAVEN_IR
        self.total_vectors = 0
        self.total_faults = 0

    def p(self, *parts: str) -> str:
        return os.path.join(self.dir, *parts)

    def irx(self, args: list[str], out=INHERIT, err=INHERIT) -> int:
        return ex([self.ir, *args], out=out, err=err)

    # quint_test FILE LABEL
    def quint_test(self, file: str, label: str) -> None:
        log = self.p("qt.log")
        if ex(["quint", "test", "--match", "vec_.*", file], out=log, merge=True) != 0:
            eprint("\n".join(read_text(log).splitlines()[-40:]))
            fail(f"{label}: real Quint execution differs from the IR evaluator")
        passing = [ln for ln in read_text(log).splitlines() if re.match(r"^\s+[0-9]+ passing", ln)]
        print("".join(passing), end="", flush=True)  # grep ... | tr -d '\n'

    # pkg LABEL SRC MODULE COUNT "SEEDS" FLAGS KINDS
    def pkg(self, label: str, src: str, mod: str, count: int, seeds: list[str], flags: list[str], kinds: list[str]) -> None:
        d = self.p(label)
        os.makedirs(d, exist_ok=True)
        if self.irx(["check", ADV, src], out=NULL) != 0:
            fail(f"{label}: not valid Odin / outside the fragment")
        if self.irx(["extract-quint", ADV, *flags, src, "-o", f"{d}/{mod}.qnt"]) != 0:
            fail(f"{label}: extraction refused")
        if self.irx(["extract-quint", ADV, *flags, src], out=f"{d}/again.qnt") != 0:
            fail(f"{label}: second extraction failed")
        if not same_bytes(f"{d}/again.qnt", f"{d}/{mod}.qnt"):
            fail(f"{label}: extraction is not deterministic")
        if self.irx(["check-quint", ADV, *flags, src, f"{d}/{mod}.qnt"], out=NULL) != 0:
            fail(f"{label}: fresh extraction is not accepted by check-quint")
        shutil.copyfile(f"{d}/{mod}.qnt", f"{d}/edited.qnt")
        with open(f"{d}/edited.qnt", "a", encoding="utf-8") as fh:
            fh.write("  // hand edit\n")
        if self.irx(["check-quint", ADV, *flags, src, f"{d}/edited.qnt"], out=NULL, err=NULL) == 0:
            fail(f"{label}: a hand-edited extraction was accepted")
        tc = f"{d}/typecheck.log"
        if ex(["quint", "typecheck", f"{d}/{mod}.qnt"], out=tc, merge=True) != 0:
            eprint(read_text(tc))
            fail(f"{label}: quint typecheck")
        all_kinds: set[str] = set()
        vec = f"{d}/{mod}_vectors.qnt"
        for seed in seeds:
            if self.irx(["quint-vectors", ADV, *flags, "--seed", seed, "--count", str(count), src, "-o", vec]) != 0:
                fail(f"{label}: vector generation")
            print(f"{label} seed {seed}: ", end="", flush=True)
            self.quint_test(vec, f"{label} (seed {seed})")
            m = re.search(r"^  // [0-9]+ vectors, [0-9]+ expected faults.*$", read_text(vec), re.MULTILINE)
            if not m:
                fail(f"{label}: no vector statistics line")
            stats = m.group(0)
            print(f" [{stats[len('  // '):]}]", flush=True)
            f_ = awk_fields(stats)
            n, fl = int(f_[1]), int(f_[3])
            self.total_vectors += n
            self.total_faults += fl
            if not n - fl > 0:
                fail(f"{label}: no in-domain vector")
            all_kinds.update(re.findall(r'fault == "[A-Za-z_]*"', read_text(vec)))
        for k in kinds:
            if f'fault == "{k}"' not in all_kinds:
                fail(f"{label}: no vector exercises the fault {k}")

    def build_native(self, name: str) -> None:
        exe = self.p(f"native_{name}")
        log = self.p(f"native_{name}.log")
        argv = [
            "odin", "build", f"tests/parity_native/runners/{name}", f"-out:{exe}",
            "-collection:raven=tests/parity_native", ATTR, "-define:RAVEN_RUNTIME_CHECKS=true",
        ]
        if ex(argv, out=log, merge=True) != 0:
            eprint(read_text(log))
            fail(f"native runner {name} does not build")
        if ex([exe], out=f"{exe}.out") != 0:
            fail(f"native runner {name} failed")

    # refuse LABEL CODE EXPECTED_EXIT SRC FLAGS...
    def refuse(self, label: str, code: str, want: int, src: str, *flags: str) -> None:
        o, err = self.p("o.qnt"), self.p("err")
        Path(o).unlink(missing_ok=True)
        rc = self.irx(["extract-quint", ADV, *flags, src, "-o", o], out=NULL, err=err)
        if rc != want:
            eprint(read_text(err))
            fail(f"{label}: extract-quint exit {rc}, wanted {want}")
        if os.path.exists(o):
            fail(f"{label}: an output file was left behind")
        if want == 1:
            if not grep(rf"^\S[^\r\n]*\.odin:[0-9]+:[0-9]+: error\[{code}\]", err):
                eprint(read_text(err))
                fail(f"{label}: no located error[{code}]")
            rc = self.irx(["quint-vectors", ADV, *flags, src, "-o", o], out=NULL, err=NULL)
            if not (rc == 1 and not os.path.exists(o)):
                fail(f"{label}: quint-vectors did not refuse")
        say(f"ok {label}")

    # mutant LABEL SRC MODULE FLAGS OLD NEW
    def mutant(self, label: str, src: str, mod: str, flags: list[str], old: str, new: str) -> None:
        d = Path(self.p(f"mut_{label}"))
        (d / "src").mkdir(parents=True)
        for f in sorted(Path(src).glob("*.odin")):
            shutil.copy(f, d / "src" / f.name)
        for f in sorted((d / "src").glob("*.odin")):
            f.write_text(sed_first(read_text(f), old, new), encoding="utf-8")
        if not dirs_differ(Path(src), d / "src"):
            fail(f"{label}: the mutation did not change the source")
        vec = str(d / f"{mod}_vectors.qnt")
        if self.irx(["quint-vectors", ADV, *flags, "--seed", "3", "--count", "10", src, "-o", vec]) != 0:
            fail(f"{label}: vector generation failed")
        if self.irx(["extract-quint", ADV, *flags, str(d / "src"), "--module", mod, "-o", str(d / f"{mod}.qnt")]) != 0:
            fail(f"{label}: the mutant is not extractable")
        if ex(["quint", "typecheck", str(d / f"{mod}.qnt")], out=NULL, err=NULL) != 0:
            fail(f"{label}: the mutant does not typecheck")
        if ex(["quint", "test", "--match", "vec_.*", vec], out=NULL, err=NULL) == 0:
            fail(f"{label}: the mutant survived the vectors")
        say(f"killed {label}")

    def native_quint(self, out: str, module: str, header_extra: list[str], rules) -> int:
        """Write the `native` Quint module from the printed result lines; returns the line count."""
        lines = []
        n = 0
        src_lines = read_text(self.p(rules[0])).splitlines()
        for line in src_lines:
            fl = awk_fields(line)
            fld = lambda i: fl[i - 1] if 0 < i <= len(fl) else ""  # noqa: E731
            term = rules[1](fld, n)
            if term is not None:
                lines.append(term)
                n += 1
        text = "\n".join(
            [f"module {module}_native {{", f'  import {module}.* from "./{module}"', *header_extra, "  run native = assert("]
            + lines
            + ["  )", "}"]
        )
        Path(out).write_text(text + "\n", encoding="utf-8")
        return sum(1 for ln in src_lines if ln != "")

    def run(self) -> None:
        h = self.h
        if shutil.which("quint", path=base_env()["PATH"]) is None:
            fail("quint is not on PATH (run through mise exec --)")
        say("== build ==")
        built = self.p("raven-ir")
        berr = self.p("build.err")
        if ex(["odin", "build", "ir/cmd", f"-out:{built}", "-o:minimal", ATTR], out=self.p("build.log"), err=berr) != 0:
            eprint(read_text(self.p("build.log")))
            eprint(read_text(berr))
            fail("odin build ir/cmd failed")
        if os.environ.get("ADVQ_IR") == "built":
            self.ir = built
        say(f"quint {capture(['quint', '--version'])}")

        say("== native parity packages: extraction, typecheck, execution against the IR evaluator ==")
        pkg = self.pkg
        pkg("01_fixed_arrays", f"{PK}/01_fixed_arrays", "fixed_arrays", 100, ["5"], [], ["Index_OOB", "Overflow"])
        pkg("02_slices", f"{PK}/02_slices", "slices", 16, ["3", "5"],
            ["--quint-bound", "slice_sum=4", "--quint-bound", "slice_clamp_mut=4"], ["Slice_OOB", "Bound_Exceeded"])
        pkg("03_loop_static", f"{PK}/03_loop_static_range", "loop_static_range", 8, ["3"], [], [])
        pkg("04_loop_while", f"{PK}/04_loop_while_decreases", "loop_while_decreases", 40, ["3"], [],
            ["Measure_Not_Decreasing", "Bound_Exceeded"])
        pkg("05_recursion", f"{PK}/05_recursion_bounded", "recursion_bounded", 24, ["3"], [], ["Bound_Exceeded"])
        pkg("07_generics", f"{PK}/07_generics_monomorph", "generics_monomorph", 8, ["3"], [], ["Overflow"])
        pkg("08_borrows", f"{PK}/08_borrows_disjoint", "borrows_disjoint", 10, ["3"],
            ["--quint-bound", "accumulate=5"], ["Index_OOB", "Slice_OOB"])
        pkg("09_writeback", f"{PK}/09_borrowed_writeback", "borrowed_writeback", 16, ["3"], [],
            ["Div_By_Zero", "Index_OOB"])
        pkg("10_ring", f"{PK}/10_ring_scheduler", "ring_scheduler", 6, ["3"],
            ["--quint-bound", "deactivate_range=5"], ["Index_OOB"])

        say("== extra cases (loops, flow, views, short circuit), invariants checked ==")
        pkg("loops_flow", f"{CASES}/loops_flow", "loops_flow", 16, ["5"], ["--check-invariants"],
            ["Bound_Exceeded", "Measure_Not_Decreasing", "Overflow"])
        pkg("slice_views", f"{CASES}/slice_views", "slice_views", 16, ["5"], ["--check-invariants"], [])
        pkg("assignment_order", f"{CASES}/assignment_order", "assignment_order", 16, ["5"], [], ["Index_OOB", "Div_By_Zero"])
        pkg("emitter_order", f"{CASES}/emitter_order", "emitter_order", 16, ["5"], [], ["Div_By_Zero"])
        pkg("borrow_effects", f"{CASES}/borrow_effects", "borrow_effects", 16, ["5"], [], ["Index_OOB"])
        pkg("emitter_checked", f"{CASES}/emitter_order", "emitter_order", 16, ["5"], ["--check-invariants"], ["Div_By_Zero"])

        say("== invariants: ignored by default, a fault with --check-invariants ==")
        inv = self.p("inv")
        os.makedirs(inv)
        lwd = "loop_while_decreases.odin"
        shutil.copy(f"{PK}/04_loop_while_decreases/{lwd}", inv)
        # an invariant that is false for some inputs
        Path(f"{inv}/{lwd}").write_text(
            sed_first(read_text(f"{inv}/{lwd}"), "spec.invariant(i < 8)", "spec.invariant(i < 3)"), encoding="utf-8"
        )
        if "spec.invariant(i < 3)" not in read_text(f"{inv}/{lwd}"):
            fail("invariant mutation did not apply")
        if self.irx(["quint-vectors", ADV, "--seed", "3", "--count", "12", inv, "-o", f"{inv}/v_plain.qnt"]) != 0:
            fail("quint-vectors failed on the mutated invariant source")
        if grep_f("Invariant_Violation", f"{inv}/v_plain.qnt"):
            fail("invariants are enforced without --check-invariants")
        if self.irx(["quint-vectors", ADV, "--check-invariants", "--seed", "3", "--count", "12", inv,
                     "-o", f"{inv}/v_checked.qnt"]) != 0:
            fail("quint-vectors --check-invariants failed")
        if not grep_f('fault == "Invariant_Violation"', f"{inv}/v_checked.qnt"):
            fail("--check-invariants produced no Invariant_Violation vector")
        if self.irx(["extract-quint", ADV, "--check-invariants", inv, "-o", f"{inv}/loop_while_decreases.qnt"]) != 0:
            fail("extract-quint --check-invariants failed")
        shutil.copyfile(f"{inv}/v_checked.qnt", f"{inv}/loop_while_decreases_vectors.qnt")
        if ex(["quint", "typecheck", f"{inv}/loop_while_decreases.qnt"], out=NULL) != 0:
            fail("invariant extraction does not typecheck")
        self.quint_test(f"{inv}/loop_while_decreases_vectors.qnt", "checked invariants")
        print(flush=True)
        # the same Quint without checking must disagree with the checked expectations
        if self.irx(["extract-quint", ADV, inv, "-o", f"{inv}/loop_while_decreases.qnt"]) != 0:
            fail("unchecked extract-quint failed")
        if ex(["quint", "test", "--match", "vec_.*", f"{inv}/loop_while_decreases_vectors.qnt"], out=NULL, err=NULL) == 0:
            fail("unchecked Quint agrees with checked-invariant vectors")
        say("invariants ok")

        say("== native Odin runners == extracted Quint (04, 05) ==")
        self.build_native("05_recursion_bounded")
        self.build_native("04_loop_while_decreases")
        empty = '{ ret: %s, fault: "" }'

        def r05(f, n):
            pre = "and " if n else ""
            if f(1) == "gcd":
                return f'    {pre}gcd_u32({f(2)}, {f(3)}) == {{ ret: {f(4)}, fault: "" }}'
            if f(1) == "even/odd":
                return (f'    {pre}is_even_u16({f(2)}) == {{ ret: {f(3)}, fault: "" }} and '
                        f'is_odd_u16({f(2)}) == {{ ret: {f(4)}, fault: "" }}')
            return None

        n05 = self.native_quint(self.p("05_recursion", "recursion_bounded_native.qnt"), "recursion_bounded", [],
                                ("native_05_recursion_bounded.out", r05))
        if ex(["quint", "test", "--match", "native", self.p("05_recursion", "recursion_bounded_native.qnt")],
              out=self.p("qt.log"), merge=True) != 0:
            eprint(read_text(self.p("qt.log")))
            fail("05: Quint disagrees with the native runner")
        say(f"05: {n05} native result lines hold in Quint")

        def r04(f, n):
            pre = "and " if n else ""
            if f(1) == "bsearch":
                return f'    {pre}bsearch_u32(arr, {f(2)}) == {{ ret: {f(3)}, fault: "" }}'
            if f(1) == "strided_sum":
                return f'    {pre}strided_sum(arr, {f(2)}) == {{ ret: {f(3)}, fault: "" }}'
            if f(1) == "tight" and f(2) == "hit":
                return f'    {pre}bsearch_tight_bound(arr, 9) == {{ ret: {f(3)}, fault: "" }}'
            if f(1) == "tight" and f(2) == "hit2":
                return f'    {pre}bsearch_tight_bound(arr, 5) == {{ ret: {f(3)}, fault: "" }}'
            return None

        n04 = self.native_quint(self.p("04_loop_while", "loop_while_decreases_native.qnt"), "loop_while_decreases",
                                ["  val arr = [1, 3, 5, 7, 9, 11, 13, 15]"],
                                ("native_04_loop_while_decreases.out", r04))
        if ex(["quint", "test", "--match", "native", self.p("04_loop_while", "loop_while_decreases_native.qnt")],
              out=self.p("qt.log"), merge=True) != 0:
            eprint(read_text(self.p("qt.log")))
            fail("04: Quint disagrees with the native runner")
        say(f"04: {n04} native result lines hold in Quint")

        say("== fail closed ==")
        refuse = self.refuse
        refuse("unbounded recursion (06)", "E_QUINT_REQUIRES_BOUND", 1, f"{PK}/06_recursion_unbounded")
        refuse("loops over a slice without a bound", "E_QUINT_REQUIRES_BOUND", 1, f"{PK}/02_slices")
        refuse("loop bound over the limit", "E_QUINT_BOUND_TOO_LARGE", 1, f"{PK}/02_slices",
               "--quint-bound", "slice_sum=1025", "--quint-bound", "slice_clamp_mut=4")
        refuse("recursion depth over the limit", "E_QUINT_BOUND_TOO_LARGE", 1, f"{PK}/06_recursion_unbounded",
               "--quint-bound", "gcd_unbounded=65")
        refuse("unknown --quint-bound procedure", "-", 2, f"{PK}/02_slices", "--quint-bound", "no_such_proc=3")
        refuse("write-back that cannot be modelled", "E_UNSUPPORTED_SYNTAX", 1, f"{CASES}/neg_short_circuit_write")
        if sum(1 for ln in read_text(self.p("err")).splitlines() if "E_UNSUPPORTED_SYNTAX" in ln) != 2:
            fail("both unmodelled write-backs must be reported")
        # a CLI bound makes package 06 extractable (the bound is part of the IR and of the header)
        q06 = self.p("06.qnt")
        if self.irx(["extract-quint", ADV, "--quint-bound", "gcd_unbounded=40", f"{PK}/06_recursion_unbounded", "-o", q06]) != 0:
            fail("06: extraction with an explicit bound failed")
        if not grep_f("// cli-bounds: gcd_unbounded=40", q06):
            fail("CLI bound not stamped into the header")
        if not grep_f("// explicit-bounds: gcd_unbounded:rec=40", q06):
            fail("recursion bound not stamped into the header")
        if ex(["quint", "typecheck", q06], out=NULL) != 0:
            fail("06: quint typecheck")
        os.makedirs(self.p("06"))
        shutil.copyfile(q06, self.p("06", "recursion_unbounded.qnt"))
        v06 = self.p("06", "recursion_unbounded_vectors.qnt")
        if self.irx(["quint-vectors", ADV, "--quint-bound", "gcd_unbounded=40", "--seed", "3", "--count", "24",
                     f"{PK}/06_recursion_unbounded", "-o", v06]) != 0:
            fail("06: vector generation")
        self.quint_test(v06, "06 with an explicit bound")
        print(flush=True)
        if not grep_f("Bound_Exceeded", v06):
            say("(no Bound_Exceeded among the 06 vectors)")

        say("== bounds are stamped, recursion is unrolled, nothing is recursive ==")
        q05 = self.p("05_recursion", "recursion_bounded.qnt")
        q04 = self.p("04_loop_while", "loop_while_decreases.qnt")
        if not grep_f("// explicit-bounds:", q05):
            fail("05: no explicit bounds in the header")
        if not grep_f("gcd_u32__d0", q05):
            fail("05: no depth-indexed definitions")
        if not grep(r"^  pure def gcd_u32__d33", q05):
            fail("05: deepest level (bound + 1) missing")
        if not grep(r"pure def gcd_u32\(", q05):
            fail("05: no entry definition")
        if not grep(r"// explicit-bounds: .*:loop_0=", q04):
            fail("04: loop bounds not stamped")
        say("ok")

        say("== mutants of the sources are killed by the original vectors ==")
        mutant = self.mutant
        slices_flags = ["--quint-bound", "slice_sum=4", "--quint-bound", "slice_clamp_mut=4"]
        mutant("slice_value", f"{PK}/02_slices", "slices", slices_flags, "xs[i] = cap", "xs[i] = cap + 1")
        mutant("slice_range", f"{PK}/02_slices", "slices", slices_flags,
               "slice_clamp_mut(b.data[lo:hi], cap)", "slice_clamp_mut(b.data[lo:hi-1], cap)")
        mutant("search_step", f"{PK}/04_loop_while_decreases", "loop_while_decreases", [], "lo = mid + 1", "lo = mid")
        mutant("dropped_flag", f"{PK}/09_borrowed_writeback", "borrowed_writeback", [],
               "slot.active = true", "slot.active = false")
        mutant("sched_count", f"{PK}/10_ring_scheduler", "ring_scheduler", ["--quint-bound", "deactivate_range=5"],
               "s.active_count += 1", "s.active_count += 2")
        mutant("recursion_arg", f"{PK}/05_recursion_bounded", "recursion_bounded", [],
               "gcd_u32(b, a % b)", "gcd_u32(b, a % b + 1)")

        # the original ran bin/raven-ir here; the native CLI is the wrapper's target, so run
        # it directly through bin/raven-ir even when ADVQ_IR=built selected another binary above.
        say("== native bin/raven-ir ==")
        w = self.p("w.qnt")
        if ex([RAVEN_IR, "extract-quint", ADV, f"{PK}/01_fixed_arrays", "-o", w], out=NULL) != 0:
            fail("bin/raven-ir extract-quint failed")
        if not same_bytes(w, self.p("01_fixed_arrays", "fixed_arrays.qnt")):
            fail("the wrapper script extracts differently")
        w10 = self.p("w10.qnt")
        if ex([RAVEN_IR, "extract-quint", ADV, "--quint-bound", "deactivate_range=5", f"{PK}/10_ring_scheduler",
               "-o", w10], out=NULL) != 0:
            fail("bin/raven-ir extract-quint with --quint-bound failed")
        if not grep_f("// cli-bounds: deactivate_range=5", w10):
            fail("wrapper: --quint-bound lost")

        say(f"advanced quint ok: {self.total_vectors} vectors ({self.total_faults} expected faults) executed by real Quint")


def gate() -> None:
    Path(".raven").mkdir(exist_ok=True)
    h = Harness("advq")
    keep = bool(os.environ.get("KEEP_ADVQ"))
    try:
        Gate(h).run()
    finally:
        if keep:
            eprint(f"kept {h.dir}")
        else:
            h.close()


if __name__ == "__main__":
    main(gate, "advanced_quint/run")
