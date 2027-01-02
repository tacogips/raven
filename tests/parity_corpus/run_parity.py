"""Multi-oracle differential gate over the native parity corpus (tests/parity_native, packages 01-10).

Run as:  mise exec -- python3 -I tests/parity_corpus/run_parity.py [--only NN_name ...] [--skip-quint] [--skip-lean]

Four oracles evaluate the SAME vectors of the SAME procedures:

  IR      the reference evaluator (ir/eval.odin) computes the expected outcome of every vector;
  Native  an Odin driver generated from those vectors (`raven-ir <backend>-vectors --native PREFIX`) is compiled with
          the real Odin compiler against the actual package (`import p "raven:packages/NN_name"`) and calls the real
          procedures; its printed results must equal the IR's, line by line. Faulting vectors: Index_OOB, Slice_OOB and
          Div_By_Zero must kill the native process (signal); the other faults (Overflow, Bound_Exceeded,
          Measure_*, ...) exist only in the semantics (Odin wraps, ignores spec.bound, and does not stop on a measure
          that does not decrease) and are counted as model-only, never run;
  Quint   the extraction is typechecked and the vectors run by real `quint test` (fault kinds compared by name);
  Lean    the extraction is compiled and the vectors are `#guard`s checked by real Lean (fault kinds by name).

All literal values of the Quint / Lean vectors and of the native expectation come from one IR Value, so
IR = Native, IR = Quint and IR = Lean (each against the same expected text) give Native = Quint = Lean.
The same seeds and counts feed both backends. The finite bounds supplied for 02, 08 and 10 cover
the sampled slices and array views. Both generated drivers and expectation files must match byte for
byte. The tighter-bound failure cases are checked separately in tests/advanced_quint/run.py.
Package 06 requires an explicit bound in Quint and is translated directly by Lean.

Negative and mutation checks (per backend): tampered expected values / fault kinds are detected by native, Quint and
Lean; seeded source mutants are re-extracted / rebuilt and must be killed by the original vectors in every oracle.

Outputs live under .raven/parity_corpus/ (each run has its own log.txt).
"""

from concurrent.futures import ThreadPoolExecutor
from threading import Lock, local
import argparse
import json
import functools
import signal
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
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
sys.path.insert(0, str(ROOT / "scripts"))
try:
    from check_modes import controls
    from fault_controls import Anchor, gate
finally:
    del sys.path[0]

_lean_path_spec = _scratch_import.spec_from_file_location("raven_lean_path", ROOT / "tests" / "_lean_path.py")
_lean_path = _scratch_import.module_from_spec(_lean_path_spec)
_lean_path_bytecode = sys.dont_write_bytecode
try:
    sys.dont_write_bytecode = True
    _lean_path_spec.loader.exec_module(_lean_path)
finally:
    sys.dont_write_bytecode = _lean_path_bytecode

PARENT = ROOT / ".raven" / "parity_corpus"
PARENT.mkdir(parents=True, exist_ok=True)
OUT = (_scratch := Scratch(PARENT, "run.")).path.resolve(strict=True)
LOG = OUT / "log.txt"
IR = None
package_log = local()
accounting = Lock()
NATIVE = ROOT / "tests" / "parity_native"
PK = NATIVE / "packages"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
ADV = "--fragment=advanced"
FORBIDDEN = re.compile(r"\b(sorry|axiom|native_decide|implemented_by|extern|unsafe|opaque|partial|csimp|ofReduceBool)\b")

ap = argparse.ArgumentParser()
ap.add_argument("--only", nargs="*", default=[])
ap.add_argument("--skip-quint", action="store_true")
ap.add_argument("--skip-lean", action="store_true")
ARGS = ap.parse_args()

def build_env() -> dict:
    env = dict(os.environ)
    env.update(json.loads(subprocess.run(["mise", "env", "--json"], capture_output=True, text=True, cwd=ROOT, check=True).stdout))
    lean = subprocess.run(["mise", "where", "github:leanprover/lean4"], capture_output=True, text=True, cwd=ROOT, check=True).stdout.strip()
    _lean_path.pin_lean_path(env, lean, ROOT)
    env.pop("LEAN_PATH", None)
    return env


ENV = build_env()


def log(text: str) -> None:
    with getattr(package_log, "path", LOG).open("a") as f:
        f.write(text + "\n")


def say(text: str) -> None:
    if hasattr(package_log, "summary"):
        package_log.summary.append(text)
    else:
        print(text, flush=True)
    log(text)


def fail(msg: str) -> None:
    say(f"FAIL: {msg}")
    raise SystemExit(1)


def run(args, env=None, timeout=1800, allow_fail=True) -> subprocess.CompletedProcess:
    args = [str(a) for a in args]
    started = time.monotonic()
    try:
        r = subprocess.run(args, capture_output=True, text=True, cwd=ROOT, env=env or ENV, timeout=timeout)
    except subprocess.TimeoutExpired:
        log("$ " + " ".join(args) + "\n  TIMEOUT")
        fail("timeout: " + " ".join(args))
    log("$ " + " ".join(args) + f"\n  exit {r.returncode} in {time.monotonic() - started:.3f} s")
    if r.returncode != 0:
        log((r.stdout + r.stderr)[-3000:])
    return r


def ir(*args, timeout=1800) -> subprocess.CompletedProcess:
    return run([IR, *args], timeout=timeout)


# name, Lean namespace, Quint module, count / seed, Quint enabled, quint flags, faults native must trap (informative)
PACKAGES = [
    ("01_fixed_arrays", "FixedArrays", "fixed_arrays", (60, 5), True, [], {"Index_OOB"}),
    ("02_slices", "Slices", "slices", (20, 3), True, ["--quint-bound", "slice_sum=16", "--quint-bound", "slice_clamp_mut=16"], {"Slice_OOB"}),
    ("03_loop_static_range", "LoopStaticRange", "loop_static_range", (12, 3), True, [], set()),
    ("04_loop_while_decreases", "LoopWhileDecreases", "loop_while_decreases", (30, 3), True, [], set()),
    ("05_recursion_bounded", "RecursionBounded", "recursion_bounded", (24, 3), True, [], set()),
    ("06_recursion_unbounded", "RecursionUnbounded", "recursion_unbounded", (24, 3), False, None, set()),
    ("07_generics_monomorph", "GenericsMonomorph", "generics_monomorph", (12, 3), True, [], set()),
    ("08_borrows_disjoint", "BorrowsDisjoint", "borrows_disjoint", (14, 3), True, ["--quint-bound", "accumulate=16"], {"Index_OOB", "Slice_OOB"}),
    ("09_borrowed_writeback", "BorrowedWriteback", "borrowed_writeback", (20, 3), True, [], {"Div_By_Zero", "Index_OOB"}),
    ("10_ring_scheduler", "RingScheduler", "ring_scheduler", (10, 3), True, ["--quint-bound", "deactivate_range=16"], {"Index_OOB"}),
]

# Native stderr text of a trapping vector, per fault kind (Odin runtime messages)
TRAP_TEXT = {
    "Index_OOB": ("out of range",),
    "Slice_OOB": ("Invalid slice indices", "out of range"),
    "Div_By_Zero": ("divide by zero", "Integer divide"),
}

totals = {"vectors": 0, "faults": 0, "native_in_domain": 0, "native_trap": 0, "native_model": 0}
per_backend: dict = {"lean": dict(totals), "quint": dict(totals)}
survivors: list = []


# ---------------------------------------------------------------------------------------------------------------
# native oracle
# ---------------------------------------------------------------------------------------------------------------

def native_build(driver: pathlib.Path, exe: pathlib.Path, collection: pathlib.Path = NATIVE) -> subprocess.CompletedProcess:
    return run(["odin", "build", driver, "-file", f"-out:{exe}", f"-collection:raven={collection}", ATTR, "-o:none"])


def parse_expected(path: pathlib.Path):
    rows = {}
    for line in path.read_text().splitlines():
        m = re.match(r"^(\d+) (.*)$", line)
        if not m or int(m.group(1)) != len(rows):
            fail(f"{path}: malformed or out-of-order expected line {line!r}")
        rows[int(m.group(1))] = m.group(2)
    return rows


def run_native_all(exe, timeout=120, mutant=False):
    if mutant:
        r = subprocess.run([exe, "all"], env=ENV, text=True, capture_output=True, timeout=timeout)
    else:
        r = run([exe, "all"], timeout=timeout)
    got = {}
    if r.returncode != 0:
        return None, r
    for line in r.stdout.splitlines():
        m = re.match(r"^(\d+) (.*)$", line)
        if not m or int(m.group(1)) in got:
            fail(f"{exe}: malformed or duplicate result {line!r}")
        got[int(m.group(1))] = m.group(2)
    return got, r


@functools.cache
def division_signal():
    """Measure how this compiler and host handle an integer division by zero."""
    exe = OUT / "division_probe"
    if native_build(pathlib.Path(__file__).with_name("division_probe.odin"), exe).returncode:
        fail("division control did not compile")
    positive = run([exe, "2"])
    if positive.returncode or positive.stdout.strip() != "500":
        fail("nonzero division control did not return 500")
    zero = run([exe, "0"])
    if zero.returncode not in {-signal.SIGTRAP, -signal.SIGILL, -signal.SIGFPE}:
        fail(f"unexpected division control status {zero.returncode}")
    return zero.returncode


def native_compare(label: str, backend: str, pdir: pathlib.Path, prefix: pathlib.Path, collection=NATIVE):
    """Build the generated driver and compare it with the IR's expectations. Returns (in_domain, trap, model)."""
    exe = pdir / f"{prefix.name}.exe"
    r = native_build(prefix.with_suffix(".odin"), exe, collection)
    if r.returncode != 0:
        fail(f"{label}/{backend}: the native driver does not build\n{(r.stdout + r.stderr)[:3000]}")
    expected = parse_expected(prefix.with_suffix(".expected"))
    in_dom = {k: v for k, v in expected.items() if not v.startswith("F:")}
    faults = {k: v for k, v in expected.items() if v.startswith("F:")}
    got, r = run_native_all(exe)
    if got is None:
        fail(f"{label}/{backend}: native run exit {r.returncode}\n{(r.stdout + r.stderr)[:2000]}")
    if got != in_dom:
        bad = [k for k in sorted(set(got) | set(in_dom)) if got.get(k) != in_dom.get(k)]
        k = bad[0]
        fail(f"{label}/{backend}: native differs from the IR evaluator on {len(bad)} vectors, first #{k}: "
             f"native {got.get(k)!r} vs IR {in_dom.get(k)!r}")
    n_trap = n_model = 0
    for k, v in sorted(faults.items()):
        m = re.match(r"^F:(\w+) (trap|model)$", v)
        kind, mode = m.group(1), m.group(2)
        if mode == "model":
            n_model += 1
            continue
        r = run([exe, k], timeout=60)
        died = r.returncode < 0
        if not died or "survived" in r.stdout:
            fail(f"{label}/{backend}: vector {k} expects {kind} but the native call did not trap (exit {r.returncode}): {r.stdout.strip()}")
        silent_division = (kind == "Div_By_Zero" and not r.stderr.strip()
                           and r.returncode == division_signal())
        if not silent_division and not any(t in r.stderr for t in TRAP_TEXT[kind]):
            fail(f"{label}/{backend}: vector {k} expects {kind}; native stderr does not say so: {r.stderr.strip()[:300]}")
        n_trap += 1
    return len(in_dom), n_trap, n_model


# ---------------------------------------------------------------------------------------------------------------
# Lean oracle
# ---------------------------------------------------------------------------------------------------------------

class LeanRoot:
    def __init__(self, d: pathlib.Path):
        self.dir = d
        (d / "proofs" / "extracted").mkdir(parents=True, exist_ok=True)
        (d / "olean" / "proofs" / "extracted").mkdir(parents=True, exist_ok=True)

    def src(self, ns):
        return self.dir / "proofs" / "extracted" / f"{ns}.lean"

    def compile(self, ns):
        return run(["lean", "-DwarningAsError=true", f"--root={self.dir}", "-o",
                    self.dir / "olean" / "proofs" / "extracted" / f"{ns}.olean", self.src(ns)])

    def check_file(self, path):
        return run(["lean", "-DwarningAsError=true", path], env=dict(ENV, LEAN_PATH=str(self.dir / "olean")))


def forbidden_in(text: str) -> list:
    text = re.sub(r"/-.*?-/", "", text, flags=re.S)
    return [m.group(0) for line in text.splitlines() for m in FORBIDDEN.finditer(re.sub(r"--.*", "", line))]


def lean_package(name, ns, count, seed, d: pathlib.Path):
    src = PK / name
    root = LeanRoot(d)
    out = root.src(ns)
    r = ir("extract-lean", ADV, "--module", ns, src, "-o", out)
    if r.returncode != 0:
        fail(f"{name}/lean: extraction refused\n{r.stderr}")
    if ir("extract-lean", ADV, "--module", ns, src).stdout != out.read_text():
        fail(f"{name}/lean: extraction is not deterministic")
    if ir("check-lean", ADV, "--module", ns, src, out).returncode != 0:
        fail(f"{name}/lean: check-lean rejects the fresh extraction")
    edited = d / "edited.lean"
    edited.write_text(out.read_text() + "-- hand edit\n")
    if ir("check-lean", ADV, "--module", ns, src, edited).returncode == 0:
        fail(f"{name}/lean: a hand-edited extraction was accepted")
    bad = forbidden_in(out.read_text())
    if bad:
        fail(f"{name}/lean: extraction contains {bad}")
    r = root.compile(ns)
    if r.returncode != 0:
        fail(f"{name}/lean: real Lean rejects the extraction\n{(r.stdout + r.stderr)[:3000]}")
    prefix = d / "native"
    vec = d / f"{ns}Vectors.lean"
    r = ir("lean-vectors", ADV, "--module", ns, "--import", f"proofs.extracted.{ns}", "--seed", seed, "--count", count,
           "--native", prefix, "--native-import", f"raven:packages/{name}", src, "-o", vec)
    if r.returncode != 0:
        fail(f"{name}/lean: vector generation\n{r.stderr}")
    r = root.check_file(vec)
    if r.returncode != 0:
        fail(f"{name}/lean: real Lean differs from the IR evaluator\n{(r.stdout + r.stderr)[:3000]}")
    return root, vec, prefix


# ---------------------------------------------------------------------------------------------------------------
# Quint oracle
# ---------------------------------------------------------------------------------------------------------------

def quint_test(path) -> subprocess.CompletedProcess:
    return run(["quint", "test", "--match", "vec_.*", path], timeout=1800)


def quint_package(name, mod, count, seed, flags, d: pathlib.Path):
    src = PK / name
    d.mkdir(parents=True, exist_ok=True)
    qnt = d / f"{mod}.qnt"
    r = ir("extract-quint", ADV, *flags, src, "-o", qnt)
    if r.returncode != 0:
        fail(f"{name}/quint: extraction refused\n{r.stderr}")
    if ir("extract-quint", ADV, *flags, src).stdout != qnt.read_text():
        fail(f"{name}/quint: extraction is not deterministic")
    if ir("check-quint", ADV, *flags, src, qnt).returncode != 0:
        fail(f"{name}/quint: check-quint rejects the fresh extraction")
    edited = d / "edited.qnt"
    edited.write_text(qnt.read_text() + "  // hand edit\n")
    if ir("check-quint", ADV, *flags, src, edited).returncode == 0:
        fail(f"{name}/quint: a hand-edited extraction was accepted")
    r = run(["quint", "typecheck", qnt])
    if r.returncode != 0:
        fail(f"{name}/quint: typecheck\n{(r.stdout + r.stderr)[:3000]}")
    prefix = d / "native"
    vec = d / f"{mod}_vectors.qnt"
    r = ir("quint-vectors", ADV, *flags, "--seed", seed, "--count", count, "--native", prefix,
           "--native-import", f"raven:packages/{name}", src, "-o", vec)
    if r.returncode != 0:
        fail(f"{name}/quint: vector generation\n{r.stderr}")
    r = quint_test(vec)
    if r.returncode != 0:
        fail(f"{name}/quint: real Quint differs from the IR evaluator\n{(r.stdout + r.stderr)[-3000:]}")
    return qnt, vec, prefix


# ---------------------------------------------------------------------------------------------------------------
# tamper helpers (negative controls on the expected values)
# ---------------------------------------------------------------------------------------------------------------

def tamper_native(prefix: pathlib.Path, d: pathlib.Path):
    """The IR expectation of one in-domain vector is changed: the native comparison must notice."""
    lines = prefix.with_suffix(".expected").read_text().splitlines()
    for i, line in enumerate(lines):
        m = re.match(r"^(\d+) R:(\d+)$", line)
        if m:
            lines[i] = f"{m.group(1)} R:{int(m.group(2)) + 1}"
            break
    else:
        for i, line in enumerate(lines):
            m = re.match(r"^(\d+) R:(true|false)$", line)
            if m:
                lines[i] = f"{m.group(1)} R:{'false' if m.group(2) == 'true' else 'true'}"
                break
        else:
            return None
    t = d / "tampered"
    shutil.copy(prefix.with_suffix(".odin"), t.with_suffix(".odin"))
    t.with_suffix(".expected").write_text("\n".join(lines) + "\n")
    return t


# ---------------------------------------------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------------------------------------------

def selected(name):
    return not ARGS.only or name in ARGS.only


def add(backend, vectors, faults, ind, trap, model):
    with accounting:
        for tgt in (totals, per_backend[backend]):
            tgt["vectors"] += vectors
            tgt["faults"] += faults
            tgt["native_in_domain"] += ind
            tgt["native_trap"] += trap
            tgt["native_model"] += model


def count_vectors(path: pathlib.Path):
    m = re.search(r"(\d+) vectors, (\d+) expected faults", path.read_text())
    return int(m.group(1)), int(m.group(2))


def check_package(row):
    name, ns, mod, sample, quint_enabled, qflags, _traps = row
    d = OUT / name
    d.mkdir()
    package_log.path = d / "log.txt"
    summary = package_log.summary = []
    lean_state, quint_state = {}, {}
    if not ARGS.skip_lean:
        root, vec, prefix = lean_package(name, ns, *sample, d / "lean")
        n, f = count_vectors(vec)
        ind, trap, model = native_compare(name, "lean", d / "lean", prefix)
        if n - f <= 0 or ind != n - f or trap + model != f:
            fail(f"{name}/lean: vector accounting {n} {f} {ind} {trap} {model}")
        native_results = ind, trap, model
        add("lean", n, f, ind, trap, model)
        lean_state[name] = (root, vec, prefix)
        say(f"  {name:26s} lean : {n:4d} vectors ({f} faults): Lean = IR; native = IR on {ind} in-domain, {trap} trapped, {model} model-only")
    if not quint_enabled:
        if ARGS.skip_quint:
            return lean_state, quint_state, summary
        r = ir("extract-quint", ADV, PK / name)
        if r.returncode != 1 or not re.search(r"^.+:\d+:\d+: error\[E_QUINT_REQUIRES_BOUND\]", r.stderr, re.M):
            fail(f"{name}/quint: must be refused with E_QUINT_REQUIRES_BOUND, got exit {r.returncode}\n{r.stderr}")
        o = d / "refused.qnt"
        if ir("quint-vectors", ADV, PK / name, "-o", o).returncode != 1 or o.exists():
            fail(f"{name}/quint: quint-vectors did not refuse")
        say(f"  {name:26s} quint: fails closed with E_QUINT_REQUIRES_BOUND (no output file); Lean translates it")
        return lean_state, quint_state, summary
    if not ARGS.skip_quint:
        qnt, vec, prefix = quint_package(name, mod, *sample, qflags, d / "quint")
        m = re.search(r"(\d+) vectors, (\d+) expected faults", vec.read_text())
        n, f = int(m.group(1)), int(m.group(2))
        if name in lean_state:
            lean_prefix = lean_state[name][2]
            for suffix in (".odin", ".expected"):
                if prefix.with_suffix(suffix).read_bytes() != lean_prefix.with_suffix(suffix).read_bytes():
                    fail(f"{name}: Lean and Quint generated different native {suffix} files")
            # The identical native program was already executed above.
            ind, trap, model = native_results
        else:
            ind, trap, model = native_compare(name, "quint", d / "quint", prefix)
        if n - f <= 0 or ind != n - f or trap + model != f:
            fail(f"{name}/quint: vector accounting {n} {f} {ind} {trap} {model}")
        add("quint", n, f, ind, trap, model)
        quint_state[name] = (qnt, vec, prefix)
        say(f"  {name:26s} quint: {n:4d} vectors ({f} faults): Quint = IR; native = IR on {ind} in-domain, {trap} trapped, {model} model-only")
    return lean_state, quint_state, summary


def main() -> None:
    if ARGS.skip_quint and ARGS.skip_lean:
        fail("at least one backend must run")
    unknown = set(ARGS.only) - {row[0] for row in PACKAGES}
    if unknown:
        fail(f"unknown packages {sorted(unknown)}")
    global IR
    say("== shared IR worker ==")
    raven = ROOT / "bin" / "raven"
    if run([raven, "ir", "build-worker"]).returncode != 0:
        fail("raven-ir worker setup failed")
    location = run([raven, "home", "--create"])
    if location.returncode != 0:
        fail("cannot locate the Raven output directory")
    IR = pathlib.Path(location.stdout.strip()) / "raven-ir"
    say(run(["odin", "version"]).stdout.strip())
    if not ARGS.skip_lean:
        say(run(["lean", "--version"]).stdout.strip())
    if not ARGS.skip_quint:
        say("quint " + run(["quint", "--version"]).stdout.strip())

    if ARGS.only:
        say("== corpus precondition: native runners == independent Python reference model ==")
        r = run([sys.executable, NATIVE / "run.py"])
        if r.returncode != 0 or "PARITY NATIVE: PASS" not in r.stdout:
            fail("tests/parity_native/run.py does not pass\n" + (r.stdout + r.stderr)[-3000:])
        say("  parity_native: PASS")

    lean_state = {}
    quint_state = {}
    say("== per package: IR evaluator x native Odin x real Lean x real Quint ==")
    workers = max(1, min(2, int(os.environ.get("MISE_JOBS", "2"))))
    with ThreadPoolExecutor(workers) as pool:
        pending = [pool.submit(check_package, row) for row in PACKAGES if selected(row[0])]
        for job in pending:
            lean, quint, summary = job.result()
            lean_state.update(lean)
            quint_state.update(quint)
            for line in summary:
                say(line)

    if not lean_state and not quint_state:
        fail("no differential vectors evaluated")
    negative_controls(lean_state, quint_state, controls())
    anchors = [
        Anchor(label, f"tests/parity_native/packages/{name}/{name[3:]}.odin", old, count)
        for label, name, old, _, count in MUTANTS if selected(name)
    ]
    if anchors:
        gate("test:parity", len(lean_state) + len(quint_state), anchors,
             lambda: mutants(lean_state, quint_state), root=ROOT)

    say("== summary ==")
    for b in ("lean", "quint"):
        t = per_backend[b]
        say(f"  {b}: {t['vectors']} vectors ({t['faults']} faults); native in-domain equal {t['native_in_domain']}, "
            f"native trapped {t['native_trap']}, model-only {t['native_model']}")
    say(f"parity ok: {totals['vectors']} vectors checked by real Quint / real Lean / native Odin against the IR evaluator")


# ---------------------------------------------------------------------------------------------------------------
# negative controls
# ---------------------------------------------------------------------------------------------------------------

def tamper_lean_value(text: str):
    """first expected result of an in-domain guard: change it."""
    m = re.search(r"(#guard \(match [^\n]*\| \.ok r => decide \(r = )\(?(-?\d+)( : (?:U?Int\d+)\))", text)
    if not m:
        return None
    new = int(m.group(2)) + 1
    return text[:m.start(2)] + str(new) + text[m.end(2):]


def tamper_lean_kind(text: str):
    m = re.search(r"RavenFault\.(Index_OOB|Slice_OOB|Div_By_Zero|Overflow|Bound_Exceeded|Measure_Not_Decreasing)\)", text)
    if not m:
        return None
    other = "Overflow" if m.group(1) != "Overflow" else "Index_OOB"
    return text[:m.start(1)] + other + text[m.end(1):]


def tamper_quint_value(text: str):
    m = re.search(r"ret: (-?\d+)", text)
    if not m:
        return None
    return text[:m.start(1)] + str(int(m.group(1)) + 1) + text[m.end(1):]


def tamper_quint_kind(text: str):
    m = re.search(r'fault == "(\w+)"', text)
    if not m:
        return None
    other = "Overflow" if m.group(1) != "Overflow" else "Index_OOB"
    return text[:m.start(1)] + other + text[m.end(1):]


def require_vector_failure(result, backend: str, label: str) -> None:
    """A missing module, type error or tool crash is not a detected mismatch."""
    output = result.stdout + result.stderr
    if backend == "Lean":
        detected = "did not evaluate to `true`" in output and ".lean:" in output
    else:
        detected = "Error [QNT508]: Assertion failed" in output and "vec_" in output
    if result.returncode != 1 or not detected:
        fail(f"{label}: expected an actual {backend} vector mismatch, "
             f"exit {result.returncode}\n{output[-800:]}")


def negative_controls(lean_state, quint_state, all_packages) -> None:
    def fixtures(state):
        return sorted(state.items(), key=lambda item: item[0] != "02_slices")

    say("== negative controls: tampered IR expectations are caught by every oracle ==")
    nd = OUT / "negative"
    nd.mkdir()
    found = 0
    covered = set()
    for name, (root, vec, prefix) in fixtures(lean_state):
        text = vec.read_text()
        for label, fn in (("value", tamper_lean_value), ("fault kind", tamper_lean_kind)):
            if not all_packages and label in covered:
                continue
            bad = fn(text)
            if bad is None:
                continue
            f = nd / f"{name}_lean_{label.replace(' ', '_')}.lean"
            f.write_text(bad)
            require_vector_failure(root.check_file(f), "Lean", f"{name}/tampered {label}")
            found += 1
            covered.add(label)
        t = tamper_native(prefix, nd) if all_packages or "native" not in covered else None
        if t is not None:
            exe = nd / f"{name}_native_tamper.exe"
            r = native_build(t.with_suffix(".odin"), exe)
            if r.returncode != 0:
                fail(f"{name}: failed to build native negative control")
            got, _ = run_native_all(exe)
            if got is None:
                fail(f"{name}: unmodified native control failed")
            exp = parse_expected(t.with_suffix(".expected"))
            if got == {k: v for k, v in exp.items() if not v.startswith("F:")}:
                fail(f"{name}: the native comparison did not notice a tampered expectation")
            found += 1
            covered.add("native")
    say(f"  lean/native: {found} tampered expectations detected")
    qfound = 0
    covered.clear()
    for name, (qnt, vec, prefix) in fixtures(quint_state):
        text = vec.read_text()
        for label, fn in (("value", tamper_quint_value), ("fault kind", tamper_quint_kind)):
            if not all_packages and label in covered:
                continue
            bad = fn(text)
            if bad is None:
                continue
            qd = nd / f"{name}_quint_{label.replace(' ', '_')}"
            qd.mkdir()
            shutil.copy(qnt, qd / qnt.name)
            (qd / vec.name).write_text(bad)
            require_vector_failure(quint_test(qd / vec.name), "Quint", f"{name}/tampered {label}")
            qfound += 1
            covered.add(label)
    say(f"  quint: {qfound} tampered expectations detected")
    lean_required, quint_required = (12, 6) if all_packages else (3, 2)
    if not ARGS.only and ((not ARGS.skip_lean and found < lean_required) or
                         (not ARGS.skip_quint and qfound < quint_required)):
        fail(f"too few negative controls ran ({found}, {qfound})")


# ---------------------------------------------------------------------------------------------------------------
# source mutants: native, Quint and Lean must each kill them with the ORIGINAL vectors
# ---------------------------------------------------------------------------------------------------------------

MUTANTS = [
    ("slice_value", "02_slices", "xs[i] = cap", "xs[i] = cap + 1", 1),
    ("slice_range", "02_slices", "slice_clamp_mut(b.data[lo:hi], cap)", "slice_clamp_mut(b.data[lo:hi-1], cap)", 1),
    ("search_step", "04_loop_while_decreases", "lo = mid + 1", "lo = mid", 2),
    ("recursion_arg", "05_recursion_bounded", "gcd_u32(b, a % b)", "gcd_u32(b, a % b + 1)", 1),
    ("dropped_flag", "09_borrowed_writeback", "slot.active = true", "slot.active = false", 2),
    ("index_wrap", "09_borrowed_writeback", "slot := &s.slots[i]", "slot := &s.slots[i % 4]", 3),
    ("sched_count", "10_ring_scheduler", "s.active_count += 1", "s.active_count += 2", 1),
    ("gcd_unbounded", "06_recursion_unbounded", "        return a\n", "        return a + 1\n", 1),
]


def mutants(lean_state, quint_state) -> None:
    say("== source mutants: killed by the original vectors in native, Lean and Quint ==")
    cfg = {p[0]: p for p in PACKAGES}
    for label, name, old, new, count in MUTANTS:
        if not selected(name):
            continue
        _, ns, mod, _lc, _qc, qflags, _t = cfg[name]
        d = OUT / f"mut_{label}"
        coll = d / "collection"
        (coll / "packages" / name).mkdir(parents=True)
        shutil.copytree(NATIVE / "spec", coll / "spec")
        matched = 0
        for f in (PK / name).glob("*.odin"):
            t = f.read_text()
            matched += t.count(old)
            (coll / "packages" / name / f.name).write_text(t.replace(old, new))
        if matched != count:
            fail(f"{label}: expected {count} source matches, got {matched}")
        killed = []
        if name in lean_state:
            root, vec, prefix = lean_state[name]
            mroot = LeanRoot(d / "lean")
            r = ir("extract-lean", ADV, "--module", ns, coll / "packages" / name, "-o", mroot.src(ns))
            if r.returncode != 0:
                fail(f"{label}: the mutant is not extractable\n{r.stderr}")
            if mroot.compile(ns).returncode != 0:
                fail(f"{label}: the Lean mutant does not compile")
            require_vector_failure(mroot.check_file(vec), "Lean", label)
            killed.append("Lean")
            exe = d / "native.exe"
            r = native_build(prefix.with_suffix(".odin"), exe, coll)
            if r.returncode != 0:
                fail(f"{label}: the native mutant driver does not build\n{(r.stdout + r.stderr)[:2000]}")
            if label in {"search_step", "recursion_arg"}:
                # Only these two mutations can intentionally remove progress.
                try:
                    got, r = run_native_all(exe, timeout=15, mutant=True)
                except subprocess.TimeoutExpired:
                    say(f"  {label}: native mutant did not terminate in 15s")
                    got = None
            else:
                got, r = run_native_all(exe, timeout=60)
            expected = parse_expected(prefix.with_suffix(".expected"))
            in_dom = {k: v for k, v in expected.items() if not v.startswith("F:")}
            native_dead = got is None or got != in_dom
            if not native_dead:
                # perhaps only the trap vectors differ
                for k, v in sorted(expected.items()):
                    if v.startswith("F:") and v.endswith("trap"):
                        rr = run([exe, k], timeout=30)
                        if rr.returncode == 0 and "survived" in rr.stdout:
                            native_dead = True
                            break
            if not native_dead:
                fail(f"{label}: the mutant survived the native comparison")
            killed.append("native")
        if name in quint_state and not ARGS.skip_quint:
            qnt, vec, _p = quint_state[name]
            qd = d / "quint"
            qd.mkdir()
            r = ir("extract-quint", ADV, *qflags, "--module", mod, coll / "packages" / name, "-o", qd / qnt.name)
            if r.returncode != 0:
                fail(f"{label}: the Quint mutant is not extractable\n{r.stderr}")
            shutil.copy(vec, qd / vec.name)
            if run(["quint", "typecheck", qd / qnt.name]).returncode != 0:
                fail(f"{label}: the Quint mutant does not typecheck")
            require_vector_failure(quint_test(qd / vec.name), "Quint", label)
            killed.append("Quint")
        say(f"  killed {label:14s} by {', '.join(killed)}")


try:
    main()
except SystemExit as error:
    sys.exit(_scratch.finish(error.code))
sys.exit(_scratch.finish(0))
