"""Advanced Lean backend gate (arrays, slices, loops, well-founded recursion, concrete generics, mutable
borrows, faults). Run as: mise exec -- python3 -I tests/advanced_lean/run.py

  1. every native parity package (01-10) is valid Odin (real `odin check`), extracts to Lean
     deterministically, is accepted by check-lean (a hand edit is rejected), compiles with real Lean
     (-DwarningAsError=true), and its differential vectors (expected values from the IR evaluator, which defines
     the semantics; faults compared by constructor name) pass as `#guard`s in real Lean.
  2. extra Odin cases (loops with break / continue / return, short circuit, slice views) get the same
     treatment, also with --check-invariants.
  3. invariants: ignored by default, Invariant_Violation with --check-invariants, and the unchecked
     extraction disagrees with the checked vectors.
  4. independent proofs (tests/advanced_lean/proofs/*.lean) compile against the extraction; `#print axioms`
     allows only propext / Classical.choice / Quot.sound; no sorry / axiom / native_decide / unsafe / ...
     in the proofs or in any extraction. A source mutant of package 06 breaks its proof.
  5. native Odin runners of packages 04 and 05 are built and run with real Odin; their printed results are
     asserted as `#guard`s on the extracted Lean (native == Lean, independent of the IR evaluator).
  6. fail closed: constructs the Lean backend cannot model are refused with a located error and no file.
  7. mutants of the sources are re-extracted and must fail the vectors of the original in real Lean.

Each run retains its own log and artifacts under .raven/advanced_lean/.
"""

import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import importlib.util as _scratch_import
_scratch_spec = _scratch_import.spec_from_file_location("raven_scratch", __import__("pathlib").Path(__file__).resolve().parents[1] / "scratch.py")
_scratch_module = _scratch_import.module_from_spec(_scratch_spec)
_scratch_sys = __import__("sys")
_scratch_bytecode = _scratch_sys.dont_write_bytecode
try:
    _scratch_sys.dont_write_bytecode = True
    _scratch_spec.loader.exec_module(_scratch_module)
finally:
    _scratch_sys.dont_write_bytecode = _scratch_bytecode
Scratch = _scratch_module.Scratch

ROOT = pathlib.Path(__file__).resolve().parents[2]

_lean_path_spec = _scratch_import.spec_from_file_location("raven_lean_path", ROOT / "tests" / "_lean_path.py")
_lean_path = _scratch_import.module_from_spec(_lean_path_spec)
_lean_path_bytecode = sys.dont_write_bytecode
try:
    sys.dont_write_bytecode = True
    _lean_path_spec.loader.exec_module(_lean_path)
finally:
    sys.dont_write_bytecode = _lean_path_bytecode

OUTPUT_PARENT = ROOT / ".raven" / "advanced_lean"
OUTPUT_PARENT.mkdir(parents=True, exist_ok=True)
OUT = (_scratch := Scratch(OUTPUT_PARENT, "run.")).path.resolve(strict=True)
LOG = OUT / "log.txt"
IR = OUT / "raven-ir"
PK = ROOT / "tests" / "parity_native" / "packages"
CASES = ROOT / "tests" / "advanced_quint" / "cases"
PROOFS = ROOT / "tests" / "advanced_lean" / "proofs"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
ADV = "--fragment=advanced"
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
FORBIDDEN = re.compile(r"\b(sorry|axiom|native_decide|implemented_by|extern|unsafe|opaque|partial|csimp|ofReduceBool)\b")

def build_env() -> dict:
    env = dict(os.environ)
    env.update(json.loads(subprocess.run(["mise", "env", "--json"], capture_output=True, text=True, cwd=ROOT, check=True).stdout))
    lean = subprocess.run(["mise", "where", "github:leanprover/lean4"], capture_output=True, text=True, cwd=ROOT, check=True).stdout.strip()
    _lean_path.pin_lean_path(env, lean, ROOT)
    env.pop("LEAN_PATH", None)
    return env


ENV = build_env()


def log(text: str) -> None:
    with LOG.open("a") as f:
        f.write(text + "\n")


def say(text: str) -> None:
    print(text, flush=True)
    log(text)


def fail(msg: str) -> None:
    say(f"FAIL: {msg}")
    sys.exit(_scratch.finish(1))


def run(args, env=None, timeout=900) -> subprocess.CompletedProcess:
    args = [str(a) for a in args]
    try:
        r = subprocess.run(args, capture_output=True, text=True, cwd=ROOT, env=env or ENV, timeout=timeout)
    except subprocess.TimeoutExpired:
        log("$ " + " ".join(args) + "\n  TIMEOUT")
        fail("timeout: " + " ".join(args))
    log("$ " + " ".join(args) + f"\n  exit {r.returncode}")
    if r.returncode != 0:
        log((r.stdout + r.stderr)[-4000:])
    return r


def ir(*args, timeout=300) -> subprocess.CompletedProcess:
    return run([IR, *args], timeout=timeout)


class Root:
    """A Lean root: <dir>/proofs/extracted/NS.lean and <dir>/olean/... for LEAN_PATH."""

    def __init__(self, d: pathlib.Path):
        self.dir = d
        (d / "proofs" / "extracted").mkdir(parents=True, exist_ok=True)
        (d / "olean" / "proofs" / "extracted").mkdir(parents=True, exist_ok=True)

    def src(self, ns: str) -> pathlib.Path:
        return self.dir / "proofs" / "extracted" / f"{ns}.lean"

    def compile(self, ns: str) -> subprocess.CompletedProcess:
        return run(["lean", "-DwarningAsError=true", f"--root={self.dir}", "-o",
                    self.dir / "olean" / "proofs" / "extracted" / f"{ns}.olean", self.src(ns)])

    def lean_env(self) -> dict:
        return dict(ENV, LEAN_PATH=str(self.dir / "olean"))

    def check_file(self, path) -> subprocess.CompletedProcess:
        return run(["lean", "-DwarningAsError=true", path], env=self.lean_env())


def snake_ns(name: str) -> str:
    return "".join(p.capitalize() for p in name.split("_"))


def forbidden_in(text: str) -> list:
    text = re.sub(r"/-.*?-/", "", text, flags=re.S)
    return [m.group(0) for line in text.splitlines() for m in FORBIDDEN.finditer(re.sub(r"--.*", "", line))]


totals = {"vectors": 0, "faults": 0}
roots: dict = {}


def package(label, src, ns, count, seeds, flags, kinds, source_args=None):
    """extract, check, compile and run the vectors of one package. Returns its Root."""
    root = Root(OUT / label)
    roots[label] = root
    src = pathlib.Path(src)
    r = run(["odin", "check", src, "-no-entry-point", f"-collection:raven={ROOT / 'tests' / 'parity_native'}", ATTR])
    if r.returncode != 0:
        fail(f"{label}: not valid Odin\n{r.stderr}")
    r = ir("check", ADV, src)
    if r.returncode != 0:
        fail(f"{label}: outside the fragment\n{r.stderr}")
    out = root.src(ns)
    r = ir("extract-lean", ADV, *flags, "--module", ns, src, "-o", out)
    if r.returncode != 0:
        fail(f"{label}: extraction refused\n{r.stderr}")
    again = ir("extract-lean", ADV, *flags, "--module", ns, src)
    if again.stdout != out.read_text():
        fail(f"{label}: extraction is not deterministic")
    if ir("check-lean", ADV, *flags, "--module", ns, src, out).returncode != 0:
        fail(f"{label}: fresh extraction is not accepted by check-lean")
    edited = root.dir / "edited.lean"
    edited.write_text(out.read_text() + "-- hand edit\n")
    if ir("check-lean", ADV, *flags, "--module", ns, src, edited).returncode == 0:
        fail(f"{label}: a hand-edited extraction was accepted")
    bad = forbidden_in(out.read_text())
    if bad:
        fail(f"{label}: extraction contains {bad}")
    r = root.compile(ns)
    if r.returncode != 0:
        fail(f"{label}: Lean rejects the extraction\n{(r.stdout + r.stderr)[:3000]}")
    seen = set()
    for seed in seeds:
        vec = root.dir / f"{ns}Vectors_{seed}.lean"
        r = ir("lean-vectors", ADV, *flags, "--module", ns, "--import", f"proofs.extracted.{ns}", "--seed", seed, "--count", count, src, "-o", vec)
        if r.returncode != 0:
            fail(f"{label}: vector generation\n{r.stderr}")
        r = root.check_file(vec)
        if r.returncode != 0:
            fail(f"{label} (seed {seed}): real Lean differs from the IR evaluator\n{(r.stdout + r.stderr)[:3000]}")
        m = re.search(r"^-- (\d+) vectors, (\d+) expected faults", vec.read_text(), re.M)
        n, f = int(m.group(1)), int(m.group(2))
        if n - f <= 0:
            fail(f"{label}: no in-domain vector")
        totals["vectors"] += n
        totals["faults"] += f
        seen |= set(re.findall(r"RavenFault\.([A-Za-z_]+)\)", vec.read_text()))
        say(f"  {label} seed {seed}: {n} vectors ({f} expected faults) pass in real Lean")
    for k in kinds:
        if k not in seen:
            fail(f"{label}: no vector exercises the fault {k} (saw {sorted(seen)})")
    return root


def check_borrow_mutant() -> None:
    """An extra decrement changes which nonzero divisors allow the call to succeed."""
    d = OUT / "borrow_mutant"
    source = d / "src"
    source.mkdir(parents=True)
    original = PK / "09_borrowed_writeback" / "borrowed_writeback.odin"
    text = original.read_text()
    if text.count("1000 / d") != 1:
        fail("borrow mutation needs a unique division")
    (source / original.name).write_text(text.replace("1000 / d", "1000 / (d - 1)"))
    if run(["odin", "check", source, "-no-entry-point", f"-collection:raven={PK.parent}", ATTR]).returncode:
        fail("borrow mutant is not valid Odin")
    root = Root(d / "lean")
    ns = "BorrowedWriteback"
    if ir("extract-lean", ADV, "--module", ns, source, "-o", root.src(ns)).returncode or root.compile(ns).returncode:
        fail("borrow mutant does not extract and compile")
    proof = PROOFS / "BorrowedWritebackProofs.lean"
    lines = proof.read_text().splitlines()
    start = next(i for i, line in enumerate(lines, 1) if line.startswith("theorem fault_mid_borrow_safe_iff "))
    stop = lines.index("#print axioms fault_mid_borrow_safe_iff") + 1
    result = root.check_file(proof)
    errors = re.findall(r"BorrowedWritebackProofs\.lean:(\d+):\d+: error: (.+)", result.stdout + result.stderr)
    if not result.returncode or not any(start <= int(i) < stop and msg.startswith(("unsolved goals", "Type mismatch", "Tactic ")) for i, msg in errors):
        fail("the altered divisor did not break the safety theorem")
    say("  killed: changing the divisor breaks fault_mid_borrow_safe_iff")


def main() -> None:
    say("== build ==")
    r = run(["odin", "build", "ir/cmd", f"-out:{IR}", "-o:minimal", ATTR])
    if r.returncode != 0:
        fail("raven-ir does not build\n" + r.stderr)
    say(run(["lean", "--version"]).stdout.strip())

    say("== native parity packages: extraction, compilation, vectors checked by real Lean ==")
    spec = [
        ("01_fixed_arrays", "FixedArrays", 100, [5, 6], ["Index_OOB", "Overflow"]),
        ("02_slices", "Slices", 24, [3, 5], ["Slice_OOB"]),
        ("03_loop_static_range", "LoopStaticRange", 8, [3], []),
        ("04_loop_while_decreases", "LoopWhileDecreases", 40, [3], ["Measure_Not_Decreasing", "Bound_Exceeded"]),
        ("05_recursion_bounded", "RecursionBounded", 24, [3], ["Bound_Exceeded"]),
        ("06_recursion_unbounded", "RecursionUnbounded", 24, [3], []),
        ("07_generics_monomorph", "GenericsMonomorph", 8, [3], ["Overflow"]),
        ("08_borrows_disjoint", "BorrowsDisjoint", 12, [3], ["Index_OOB", "Slice_OOB"]),
        ("09_borrowed_writeback", "BorrowedWriteback", 16, [3], ["Div_By_Zero", "Index_OOB"]),
        ("10_ring_scheduler", "RingScheduler", 8, [3], ["Index_OOB"]),
    ]
    pk_root = {}
    for name, ns, count, seeds, kinds in spec:
        pk_root[name] = package(name, PK / name, ns, count, seeds, [], kinds)

    say("== extra cases (loops, flow, views, short circuit), invariants checked ==")
    package("loops_flow", CASES / "loops_flow", "LoopsFlow", 16, [5], ["--check-invariants"],
            ["Bound_Exceeded", "Measure_Not_Decreasing", "Overflow"])
    package("slice_views", CASES / "slice_views", "SliceViews", 16, [5], ["--check-invariants"], [])
    package("assignment_order", CASES / "assignment_order", "AssignmentOrder", 16, [5], [], ["Index_OOB", "Div_By_Zero"])
    package("unicode_shadow", CASES / "unicode_shadow", "UnicodeShadow", 8, [5], [], [])
    package("emitter_order", CASES / "emitter_order", "EmitterOrder", 16, [5], [], ["Div_By_Zero"])
    package("borrow_effects", CASES / "borrow_effects", "BorrowEffects", 16, [5], [], ["Index_OOB"])
    package("emitter_checked", CASES / "emitter_order", "EmitterOrder", 16, [5], ["--check-invariants"], ["Div_By_Zero"])

    say("== invariants: ignored by default, a fault with --check-invariants ==")
    inv = OUT / "inv_src"
    inv.mkdir()
    text = (PK / "04_loop_while_decreases" / "loop_while_decreases.odin").read_text()
    if "spec.invariant(i < 8)" not in text:
        fail("invariant anchor missing in package 04")
    (inv / "loop_while_decreases.odin").write_text(text.replace("spec.invariant(i < 8)", "spec.invariant(i < 3)"))
    ns = "LoopWhileDecreases"
    chk = Root(OUT / "inv_checked")
    unc = Root(OUT / "inv_unchecked")
    plain = OUT / "inv_plain.lean"
    r = ir("lean-vectors", ADV, "--module", ns, "--import", f"proofs.extracted.{ns}", "--seed", 3, "--count", 12, inv, "-o", plain)
    if r.returncode != 0 or "Invariant_Violation" in plain.read_text():
        fail("invariants are enforced without --check-invariants")
    checked = OUT / "inv_checked.lean"
    r = ir("lean-vectors", ADV, "--check-invariants", "--module", ns, "--import", f"proofs.extracted.{ns}", "--seed", 3, "--count", 12, inv, "-o", checked)
    if r.returncode != 0 or "RavenFault.Invariant_Violation" not in checked.read_text():
        fail("--check-invariants produced no Invariant_Violation vector")
    if ir("extract-lean", ADV, "--check-invariants", "--module", ns, inv, "-o", chk.src(ns)).returncode != 0:
        fail("extraction with --check-invariants refused")
    if ir("extract-lean", ADV, "--module", ns, inv, "-o", unc.src(ns)).returncode != 0:
        fail("extraction refused")
    if chk.compile(ns).returncode != 0 or unc.compile(ns).returncode != 0:
        fail("invariant extractions do not compile")
    if "-- check-invariants: true" not in chk.src(ns).read_text() or "-- check-invariants: false" not in unc.src(ns).read_text():
        fail("check-invariants not stamped into the header")
    r = chk.check_file(checked)
    if r.returncode != 0:
        fail("checked extraction disagrees with the checked vectors\n" + (r.stdout + r.stderr)[:2000])
    if unc.check_file(checked).returncode == 0:
        fail("unchecked Lean agrees with checked-invariant vectors")
    say("  invariants ok")

    say("== independent proofs (no sorry / axiom / native_decide) ==")
    proofs = [
        ("RecursionUnboundedProofs.lean", "06_recursion_unbounded", ["gcd_unbounded_total"]),
        ("LoopWhileDecreasesProofs.lean", "04_loop_while_decreases", ["strided_sum_zero_step"]),
        ("BorrowedWritebackProofs.lean", "09_borrowed_writeback",
         ["fault_mid_borrow_zero_never_ok", "fault_mid_borrow_zero_fault", "fault_mid_borrow_safe_iff", "bump_or_abort_oob"]),
    ]
    for fname, pkg, theorems in proofs:
        path = PROOFS / fname
        bad = forbidden_in(path.read_text())
        if bad:
            fail(f"{fname}: contains {bad}")
        r = pk_root[pkg].check_file(path)
        if r.returncode != 0:
            fail(f"{fname}: does not check\n{(r.stdout + r.stderr)[:3000]}")
        axioms = {}
        for m in re.finditer(r"'([^']+)' depends on axioms: \[([^\]]*)\]", r.stdout + r.stderr):
            axioms[m.group(1)] = {a.strip() for a in m.group(2).split(",") if a.strip()}
        for t in theorems:
            if t not in axioms:
                fail(f"{fname}: no axiom report for {t}")
            if not axioms[t] <= ALLOWED_AXIOMS:
                fail(f"{fname}: {t} depends on {sorted(axioms[t] - ALLOWED_AXIOMS)}")
        say(f"  {fname}: {', '.join(theorems)} (axioms: {sorted(set().union(*axioms.values()))})")
    check_borrow_mutant()
    # the proof is about the extraction of the source: a source mutant breaks it
    mut = OUT / "proof_mutant"
    (mut / "src").mkdir(parents=True)
    t = (PK / "06_recursion_unbounded" / "recursion_unbounded.odin").read_text()
    if t.count("        return a\n") != 1:
        fail("proof mutant anchor missing")
    (mut / "src" / "recursion_unbounded.odin").write_text(t.replace("        return a\n", "        return a + 1\n"))
    mroot = Root(mut / "root")
    if ir("extract-lean", ADV, "--module", "RecursionUnbounded", mut / "src", "-o", mroot.src("RecursionUnbounded")).returncode != 0:
        fail("proof mutant is not extractable")
    if mroot.compile("RecursionUnbounded").returncode != 0:
        fail("proof mutant does not compile")
    if mroot.check_file(PROOFS / "RecursionUnboundedProofs.lean").returncode == 0:
        fail("the gcd proof survived a source mutant")
    say("  killed: the gcd proof fails against a mutated source")

    say("== native Odin runners == extracted Lean (04, 05) ==")

    def native(name):
        exe = OUT / f"native_{name}"
        r = run(["odin", "build", ROOT / "tests" / "parity_native" / "runners" / name, f"-out:{exe}",
                 f"-collection:raven={ROOT / 'tests' / 'parity_native'}", ATTR, "-define:RAVEN_RUNTIME_CHECKS=true"])
        if r.returncode != 0:
            fail(f"native runner {name} does not build\n{r.stderr}")
        r = run([exe])
        if r.returncode != 0:
            fail(f"native runner {name} failed\n{r.stdout}{r.stderr}")
        return [ln.split() for ln in r.stdout.splitlines() if ln.strip()]

    lines = native("05_recursion_bounded")
    guards = ["import proofs.extracted.RecursionBounded", ""]
    for w in lines:
        if w[0] == "gcd":
            guards.append(f"#guard (match RecursionBounded.gcd_u32 ({w[1]} : UInt32) ({w[2]} : UInt32) with | .ok r => decide (r = ({w[3]} : UInt32)) | .error _ => false)")
        elif w[0] == "even/odd":
            guards.append(f"#guard (match RecursionBounded.is_even_u16 ({w[1]} : UInt16) with | .ok r => decide (r = {w[2]}) | .error _ => false)")
            guards.append(f"#guard (match RecursionBounded.is_odd_u16 ({w[1]} : UInt16) with | .ok r => decide (r = {w[3]}) | .error _ => false)")
        else:
            fail(f"unexpected native line {w}")
    f05 = OUT / "Native05.lean"
    f05.write_text("\n".join(guards) + "\n")
    r = pk_root["05_recursion_bounded"].check_file(f05)
    if r.returncode != 0:
        fail("05: Lean disagrees with the native runner\n" + (r.stdout + r.stderr)[:3000])
    say(f"  05: {len(lines)} native result lines hold in Lean")

    lines = native("04_loop_while_decreases")
    arr = "(#v[1, 3, 5, 7, 9, 11, 13, 15] : Vector UInt32 8)"
    guards = ["import proofs.extracted.LoopWhileDecreases", ""]
    for w in lines:
        if w[0] == "bsearch":
            guards.append(f"#guard (match LoopWhileDecreases.bsearch_u32 {arr} ({w[1]} : UInt32) with | .ok r => decide (r = ({w[2]} : UInt32)) | .error _ => false)")
        elif w[0] == "strided_sum":
            guards.append(f"#guard (match LoopWhileDecreases.strided_sum {arr} ({w[1]} : UInt32) with | .ok r => decide (r = ({w[2]} : UInt64)) | .error _ => false)")
        elif w[0] == "tight" and w[1] in ("hit", "hit2"):
            key = 9 if w[1] == "hit" else 5
            guards.append(f"#guard (match LoopWhileDecreases.bsearch_tight_bound {arr} ({key} : UInt32) with | .ok r => decide (r = ({w[2]} : UInt32)) | .error _ => false)")
        else:
            fail(f"unexpected native line {w}")
    f04 = OUT / "Native04.lean"
    f04.write_text("\n".join(guards) + "\n")
    r = pk_root["04_loop_while_decreases"].check_file(f04)
    if r.returncode != 0:
        fail("04: Lean disagrees with the native runner\n" + (r.stdout + r.stderr)[:3000])
    say(f"  04: {len(lines)} native result lines hold in Lean")

    say("== fail closed ==")
    neg = OUT / "neg"

    def refuse(label, src, want_codes, expect_count=None):
        o = OUT / "refused.lean"
        o.unlink(missing_ok=True)
        r = ir("extract-lean", ADV, src, "-o", o)
        if r.returncode != 1:
            fail(f"{label}: extract-lean exit {r.returncode}, wanted 1\n{r.stderr}")
        if o.exists():
            fail(f"{label}: an output file was left behind")
        for code in want_codes:
            if not re.search(rf"^\S[^\r\n]*\.odin:\d+:\d+: error\[{code}\]", r.stderr, re.M):
                fail(f"{label}: no located error[{code}]\n{r.stderr}")
        if expect_count is not None and r.stderr.count("error[") != expect_count:
            fail(f"{label}: expected {expect_count} errors\n{r.stderr}")
        v = ir("lean-vectors", ADV, src, "-o", o)
        if v.returncode != 1 or o.exists():
            fail(f"{label}: lean-vectors did not refuse")
        if ir("check-lean", ADV, src, ROOT / "tests" / "advanced_lean" / "run.py").returncode == 0:
            fail(f"{label}: check-lean accepted a foreign file")
        say(f"  ok {label}")

    refuse("write-back that cannot be modelled", CASES / "neg_short_circuit_write", ["E_UNSUPPORTED_SYNTAX"], 2)
    header = 'package neg\n\nimport "raven:spec"\n\n'
    cases = {
        "loop_in_recursion": header + """@(raven_checked)
f :: proc(n: u32) -> u32 {
    spec.decreases(n)
    spec.bound(4)
    if n == 0 { return 0 }
    acc: u32 = 0
    for i in u32(0) ..< 3 {
        acc += i
    }
    return acc + f(n - 1)
}
""",
        "call_in_spec": header + """@(raven_checked)
g :: proc(n: u32) -> u32 { return n }

@(raven_checked)
h :: proc(n: u32) -> u32 {
    k := n
    for k > 0 {
        spec.decreases(g(k))
        k -= 1
    }
    return k
}
""",
    }
    for label, text in cases.items():
        d = neg / label
        d.mkdir(parents=True)
        (d / f"{label}.odin").write_text(text)
        r = run(["odin", "check", d, "-no-entry-point", f"-collection:raven={ROOT / 'tests' / 'parity_native'}", ATTR])
        if r.returncode != 0:
            fail(f"{label}: sample is not valid Odin\n{r.stderr}")
        # a call in a spec expression is already rejected by the frontend (specs are pure)
        refuse(label, d, ["E_SPEC_INVALID" if label == "call_in_spec" else "E_UNSUPPORTED_SYNTAX"])
    # recursion without a measure is refused by the frontend / gate
    d = neg / "no_measure"
    d.mkdir(parents=True)
    (d / "no_measure.odin").write_text(header + """@(raven_checked)
f :: proc(n: u32) -> u32 {
    if n == 0 { return 0 }
    return f(n - 1)
}
""")
    refuse("recursion without a measure", d, ["E_RECURSION_NO_MEASURE"])
    # an explicit extraction of an unbounded recursion is fine for Lean (and refused by Quint)
    r = ir("extract-quint", ADV, PK / "06_recursion_unbounded")
    if r.returncode != 1 or "E_QUINT_REQUIRES_BOUND" not in r.stderr:
        fail("package 06 should still need a bound for Quint")
    say("  ok 06 is extractable for Lean without a bound (Quint refuses it)")
    r = ir("extract-lean", ADV, "--bogus-flag", PK / "01_fixed_arrays")
    if r.returncode != 2:
        fail(f"unknown option exit {r.returncode}, wanted 2")

    say("== mutants of the sources are killed by the original vectors ==")
    mutants = [
        ("slice_value", "02_slices", "Slices", "xs[i] = cap", "xs[i] = cap + 1"),
        ("slice_range", "02_slices", "Slices", "slice_clamp_mut(b.data[lo:hi], cap)", "slice_clamp_mut(b.data[lo:hi-1], cap)"),
        ("search_step", "04_loop_while_decreases", "LoopWhileDecreases", "lo = mid + 1", "lo = mid"),
        ("dropped_flag", "09_borrowed_writeback", "BorrowedWriteback", "slot.active = true", "slot.active = false"),
        ("sched_count", "10_ring_scheduler", "RingScheduler", "s.active_count += 1", "s.active_count += 2"),
        ("recursion_arg", "05_recursion_bounded", "RecursionBounded", "gcd_u32(b, a % b)", "gcd_u32(b, a % b + 1)"),
    ]
    for label, pkg, ns, old, new in mutants:
        d = OUT / f"mut_{label}"
        (d / "src").mkdir(parents=True)
        changed = False
        for f in (PK / pkg).glob("*.odin"):
            t = f.read_text()
            if old in t:
                changed = True
            (d / "src" / f.name).write_text(t.replace(old, new))
        if not changed:
            fail(f"{label}: the mutation did not change the source")
        vec = OUT / pkg / f"{ns}Vectors_{spec_seed(pkg, spec)}.lean"
        mroot = Root(d / "root")
        r = ir("extract-lean", ADV, "--module", ns, d / "src", "-o", mroot.src(ns))
        if r.returncode != 0:
            fail(f"{label}: the mutant is not extractable\n{r.stderr}")
        if mroot.compile(ns).returncode != 0:
            fail(f"{label}: the mutant does not compile")
        if mroot.check_file(vec).returncode == 0:
            fail(f"{label}: the mutant survived the vectors")
        say(f"  killed {label}")

    say(f"advanced lean ok: {totals['vectors']} vectors ({totals['faults']} expected faults) checked by real Lean")


def spec_seed(pkg, spec):
    for name, _ns, _count, seeds, _kinds in spec:
        if name == pkg:
            return seeds[0]
    raise KeyError(pkg)


if __name__ == "__main__":
    main()
    sys.exit(_scratch.finish(0))
