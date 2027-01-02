"""Native, evaluator, Quint and Lean comparison for advanced Odin value types."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import tempfile
from threading import Lock
import time

ROOT = Path(__file__).resolve().parents[1]
CASES = ROOT / "tests/ir_types"
VALID = CASES / "valid"
IR = ROOT / "bin/raven-ir"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
ADV = "--fragment=advanced"
BOUND = "--quint-bound", "sum=8"
TIMEOUT = 1800

REFUSALS = {
    "array_ellipsis": ("E_PARSE 3:23", "E_PARSE 4:1"),
    "array_length": ("E_ARRAY_LEN 3:22",),
    "bare_result": ("E_ARITY 3:31",),
    "distinct": ("E_TYPE_MISMATCH 4:35",),
    "if_init_scope": ("E_UNKNOWN_IDENT 5:12",),
    "int_mixing": ("E_TYPE_MISMATCH 3:45",),
    "named_duplicate": ("E_ARITY 4:40",),
    "named_fault": ("E_ARITY 4:37",),
    "named_missing": ("E_ARITY 4:31",),
    "named_order": ("E_ARITY 4:40",),
    "named_unknown": ("E_ARITY 4:33",),
    "range_mutates": ("E_LOOP 5:14",),
    "range_reference": ("E_LOOP 4:9",),
    "tuple_arity": ("E_ARITY 5:5",),
    "tuple_overlap": ("E_ALIAS_OVERLAP 5:11",),
    "uintptr": ("E_PLATFORM_INT 3:16",),
    "using_conflict": ("E_USING 4:33",),
    "using_pointer": ("E_USING 4:21",),
    "when_cycle": ("E_CONST_CYCLE 3:1", "E_WHEN 5:6"),
    "when_runtime": ("E_WHEN 4:10",),
    "word_literal": ("E_CONST_RANGE 3:32",),
}

ORACLES = {
    "w_distinct": "R:{7,1,9,true}",
    "w_when": "R:{11,13,%d}" % (17 if platform.system() == "Darwin" and platform.machine() == "arm64" else 19),
    "w_default": "R:34",
    "w_named": "R:72",
    "w_swap": "R:{7,2,72,3}",
    "w_elements_disjoint": "R:{2,60,2}",
    "w_elements_coincident": "R:{60,7,2}",
    "w_elements_oob": "F:Index_OOB trap",
    "w_select": "R:{99,4}",
    "w_using": "R:{5,8,5}",
    "w_words": "R:{-9223372036854775808,18446744073709551615,1}",
    "w_ranges": "R:{12,23,0,3,12}",
    "w_continue": "R:{5,14}",
    "w_bound": "R:8",
    "w_oob": "F:Index_OOB trap",
    "w_untyped_range": "R:6",
    "w_array_length": "R:2",
    "w_state_pair": "R:{7,2,7}",
    "w_inferred_default": "R:4",
}

MUTANTS = {
    "swap": ("a, b = b, a", "a, b = a, b", "w_swap", "R:{2,7,27,8}"),
    "default": ("units: u32 = 4", "units: u32 = 5", "w_default", "R:35"),
}

LOCK = Lock()


def need(condition, message):
    if not condition:
        raise RuntimeError(message)


def log(message):
    with LOCK, LOG.open("a") as stream:
        stream.write(message + "\n")


def run(args, *, cwd=ROOT, env=None, expected=0):
    args = [str(arg) for arg in args]
    start = time.monotonic()
    try:
        result = subprocess.run(args, cwd=cwd, env=env, capture_output=True, text=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired as error:
        log(f"{args!r} in {cwd}\nTIMEOUT\n{error.stdout!r}\n{error.stderr!r}")
        raise
    log(f"{args!r} in {cwd}\nexit {result.returncode} in {time.monotonic() - start:.3f}s\n"
        f"{result.stdout}{result.stderr}")
    if expected is not None:
        need(result.returncode == expected,
             f"Expected exit {expected}, got {result.returncode} for {args!r}\n{(result.stdout + result.stderr)[-1600:]}")
    return result


def raven(verb, *args, **kwargs):
    return run([IR, verb, ADV, *args], **kwargs)


def verify_refusals():
    paths = {path.stem: path for path in (CASES / "invalid").glob("*.odin")}
    need(paths.keys() == REFUSALS.keys(), "Refusal fixtures differ from the exact diagnostic inventory")
    env = dict(os.environ, RAVEN_IR_NO_ODIN_CHECK="1")
    for name, codes in REFUSALS.items():
        source = paths[name]
        diag = raven("check", source, env=env, expected=1).stderr
        found = tuple(f"{code} {line}:{col}" for line, col, code in
                      re.findall(r"\.odin:(\d+):(\d+): error\[([A-Z_]+)\]:", diag))
        need(found == codes, f"{source.name} returned {found}, expected {codes}")
        for backend, suffix in (("quint", ".qnt"), ("lean", ".lean")):
            out = OUT / (name + suffix)
            refusal = raven(f"extract-{backend}", "--module", "Types", source, "-o", out, expected=1)
            need(not out.exists() and refusal.stdout == "", f"{backend} published a partial result for {name}")
    log(f"{len(paths)} source refusals checked with exact diagnostics and both extraction commands")


def extract(backend, source, dest):
    args = BOUND if backend == "quint" else ()
    path = dest / ("Types.qnt" if backend == "quint" else "proofs/extracted/Types.lean")
    path.parent.mkdir(parents=True, exist_ok=True)
    raven(f"extract-{backend}", "--module", "Types", *args, source, "-o", path)
    raven(f"check-{backend}", "--module", "Types", *args, source, path)
    need(path.stat().st_size > 0, f"Empty {backend} extraction")
    return path


def vectors(backend, source, dest):
    extra = BOUND if backend == "quint" else ("--import", "proofs.extracted.Types")
    target = dest / ("Types_vectors.qnt" if backend == "quint" else "TypesVectors.lean")
    prefix = dest / f"native_{backend}"
    raven(f"{backend}-vectors", "--module", "Types", *extra, "--seed", 17, "--count", 4,
          "--native", prefix, "--native-import", "cases:valid", source, "-o", target)
    return target, prefix.with_suffix(".odin"), prefix.with_suffix(".expected")


def lean(dest, *args, expected=0):
    env = dict(os.environ, LEAN_PATH=str(dest.resolve()))
    return run([LEAN, *args], cwd=dest, env=env, expected=expected)


def build_lean(dest):
    lean(dest, "-o", "proofs/extracted/Types.olean", "proofs/extracted/Types.lean")


def native_executable(driver, dest, collection):
    exe = dest / "native-driver"
    flags = ("-file", f"-collection:cases={collection}", ATTR)
    run(["odin", "check", driver, *flags])
    run(["odin", "build", driver, *flags, "-o:none", f"-out:{exe}"])
    return exe


def read_rows(expected, driver, procedures):
    rows = {}
    owners = {name: [] for name in procedures}
    for index, line in enumerate(expected.read_text().splitlines()):
        key, sep, value = line.partition(" ")
        need(sep and key == str(index) and value, f"Malformed expected row {line!r}")
        rows[index] = value
    # Every indexed native procedure corresponds to a vector that actually executes.
    for key, name in re.findall(r"^v_(\d+) :: proc\(\) \{ // (\w+)$", driver.read_text(), re.M):
        need(name in owners and int(key) in rows, f"Undeclared vector procedure {name}")
        owners[name].append(int(key))
    need(rows and all(owners.values()), "Some procedures have no executed native vector")
    return rows, owners


def comparable(rows):
    return {key: val for key, val in rows.items() if not val.startswith("F:")}


def actual_rows(exe):
    stdout = run([exe, "all"]).stdout
    result = {}
    for line in stdout.splitlines():
        index, sep, value = line.partition(" ")
        need(index.isdigit() and sep and int(index) not in result, f"Invalid native row {line!r}")
        result[int(index)] = value
    return stdout, result


def check_native(exe, rows):
    stdout, got = actual_rows(exe)
    data = comparable(rows)
    need(got == data and stdout == "".join(f"{i} {row}\n" for i, row in data.items()), "Native stdout differs")
    traps = 0
    for idx, row in rows.items():
        if row.endswith(" trap"):
            result = run([exe, idx], expected=None)
            reason = {"F:Index_OOB trap": "out of range", "F:Div_By_Zero trap": "divide by zero",
                      "F:Slice_OOB trap": "Invalid slice indices"}[row]
            need(result.returncode < 0 and reason.lower() in result.stderr.lower() and not result.stdout,
                 f"Native vector {idx} failed to trap with {row}")
            traps += 1
    return len(got), traps


def verify_native(driver, dest, rows):
    return check_native(native_executable(driver, dest, CASES), rows)


def quint_vectors(path, *, expected=0, match="vec_.*"):
    return run(["quint", "test", "--match", match, path], expected=expected)


def verify_proof_audit(result):
    names = {"word_successor", "checked_update_success", "checked_update_rollback",
             "swap_witness", "default_witness", "base_constant", "values_constant"}
    lines = re.findall(r"^'Types\.(\w+)' (?:depends on axioms: \[([^]]*)\]|does not depend on any axioms)",
                       result.stdout, re.M)
    need({name for name, _ in lines} == names, "Lean axiom audit omitted a theorem")
    allowed = {"propext", "Classical.choice", "Quot.sound"}
    for name, axioms in lines:
        need(not axioms or set(axioms.split(", ")) <= allowed, f"{name} depends on {axioms}")


def verify_lean(dest, suite, procedures):
    build_lean(dest)
    lean(dest, suite.name)
    for proc in procedures:
        need(f"-- {proc}\n#guard " in suite.read_text(), f"Lean has no guard for {proc}")
    shutil.copyfile(CASES / "TypesProofs.lean", dest / "TypesProofs.lean")
    verify_proof_audit(lean(dest, "TypesProofs.lean"))
    more = dest / "Bounds.lean"
    more.write_text("import proofs.extracted.Types\n#guard (Types.sum #[1,1,1,1,1,1,1,1,1]).toBool\n"
                    "#guard (Types.sum #[1,1,1,1,1,1,1,1,1]).toOption == some 9\n")
    lean(dest, more.name)


def verify_quint(model, suite, procedures):
    run(["quint", "typecheck", model])
    result = quint_vectors(suite)
    for proc in procedures:
        need(re.search(rf"\bvec_{re.escape(proc)}_0\b", result.stdout), f"Quint did not execute a run for {proc}")


def verify_spec(dest):
    spec = dest / "types_spec.qnt"
    shutil.copyfile(CASES / spec.name, spec)
    spec_runs = quint_vectors(spec).stdout
    for witness in ("vec_collection_bound", "vec_aggregate_constants", "vec_checked_boundaries",
                    "vec_reaches_success", "vec_reaches_rollback"):
        need(re.search(rf"\bok {witness} passed [1-9]\d* test", spec_runs), f"Quint did not execute {witness}")
    args = ["quint", "run", spec, "--main", "types_spec", "--backend", "rust",
            "--max-samples", "48", "--max-steps", "2", "--seed", "17", "--verbosity", "2"]
    result = run([*args, "--invariant", "safe"])
    need("[ok]" in result.stdout, "Rust simulation omitted a verdict")


def verify_mutant(name, clean, clean_rows, owners, clean_driver, lean_suite, quint_suite):
    old, new, witness, expected_row = MUTANTS[name]
    dest = OUT / name
    source = dest / "valid"
    shutil.copytree(VALID, source)
    file = source / "types.odin"
    original = file.read_text()
    need(original.count(old) == 1, f"Mutation anchor for {name} must be unique")
    file.write_text(original.replace(old, new))
    run(["odin", "check", source, "-vet", "-no-entry-point", ATTR])
    raven("check", source)
    for backend in ("quint", "lean"):
        extract(backend, source, dest)
    qpath = dest / quint_suite.name
    lpath = dest / lean_suite.name
    shutil.copyfile(quint_suite, qpath)
    shutil.copyfile(lean_suite, lpath)
    quint_failure = quint_vectors(qpath, expected=1, match=rf"^vec_{witness}_0$")
    need("vec_" + witness + "_0" in quint_failure.stdout and
         "Assertion failed" in quint_failure.stdout + quint_failure.stderr,
         f"{name} did not fail the intended unchanged Quint run")
    build_lean(dest)
    failure = lean(dest, lpath.name, expected=1).stdout
    current = ""
    want_lines = set()
    for lineno, line in enumerate(lean_suite.read_text().splitlines(), 1):
        if re.fullmatch(r"-- \w+", line):
            current = line[3:]
        if current == witness and line.startswith("#guard "):
            want_lines.add(lineno)
    misses = set(map(int, re.findall(r"TypesVectors\.lean:(\d+):\d+: error: Expression", failure)))
    need(misses & want_lines and "did not evaluate to `true`" in failure, f"{name} did not fail a guard for {witness}")
    shutil.copyfile(clean / "TypesProofs.lean", dest / "TypesProofs.lean")
    proof = lean(dest, "TypesProofs.lean", expected=1).stdout
    theorem_line = next(i for i, line in enumerate((dest / "TypesProofs.lean").read_text().splitlines(), 1)
                        if line.startswith(f"theorem {name}_witness"))
    need(f"TypesProofs.lean:{theorem_line}:" in proof and "error: Tactic `rfl` failed" in proof,
         f"{name} did not invalidate {name}_witness")
    exe = native_executable(clean_driver, dest, dest)
    _, actual = actual_rows(exe)
    _, driver, expected = vectors("quint", source, dest)
    rows, _ = read_rows(expected, driver, owners)
    ids = owners[witness]
    need(actual.keys() == comparable(clean_rows).keys(), f"{name} changed the set of native result rows")
    need(all(actual[i] == rows[i] == expected_row and clean_rows[i] != expected_row for i in ids),
         f"{name} did not change native and evaluator witness rows to {expected_row}")
    log(f"{name} changed {witness} from {clean_rows[ids[0]]} to {expected_row} and failed the original model checks")


def verify_allocation():
    stage = OUT / "allocation-check"
    source = stage / "tests/ir_allocation"
    shutil.copytree(ROOT / "tests/ir_allocation", source)
    shutil.copytree(ROOT / "tests/ir_concurrency", stage / "tests/ir_concurrency")
    shutil.copytree(ROOT / "ir", stage / "ir", ignore=shutil.ignore_patterns("*_test.odin", "adv_tests", "cmd"))
    hooks = stage / "ir/alloc_gate.odin"
    hooks.write_text(hooks.read_text().replace("when ODIN_TEST", "when true"))
    for file in source.glob("*.odin"):
        file.write_text(file.read_text().removeprefix("#+test\n").replace("@(test)\n", ""))
    run(["odin", "check", source, "-vet", "-no-entry-point", ATTR])
    run([ROOT / "bin/raven", "builds", "odin", "test", "tests/ir_allocation", "-vet", "-o:none", ATTR,
         "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "--",
         "-tests:ir_types_allocation_refusals,ir_types_checked_rollback"],
        env=dict(os.environ, RAVEN_SHARED_TESTS="off"))


def main():
    start = time.monotonic()
    clean = OUT / "clean"
    clean.mkdir()
    run(["odin", "check", VALID, "-vet", "-no-entry-point", ATTR])
    raven("check", VALID)
    target_override = raven("check", VALID, env=dict(os.environ, RAVEN_ODIN_FLAGS="-target:windows_amd64"), expected=2)
    need("requires the native target" in target_override.stderr, "Advanced extraction accepted a target override")
    raven("obligations", VALID)
    bounds = raven("bounds", VALID).stdout
    need("unbounded loop in sum" in bounds and "1 unbounded" in bounds, "Expected exactly one slice bound gap")
    model_ir = json.loads(raven("dump", VALID).stdout)
    procedures = {p["name"] for p in model_ir["procs"]}
    need(ORACLES.keys() <= procedures and model_ir["word_bits"] == 64, "Incomplete witness package")
    with ThreadPoolExecutor(max_workers=3) as pool:
        refusals = pool.submit(verify_refusals)
        qmodel_job = pool.submit(extract, "quint", VALID, clean)
        lmodel_job = pool.submit(extract, "lean", VALID, clean)
        qmodel = qmodel_job.result()
        lmodel_job.result()
        qvectors = pool.submit(vectors, "quint", VALID, clean)
        lvectors = pool.submit(vectors, "lean", VALID, clean)
        quint_suite, driver, expected = qvectors.result()
        lean_suite, lean_driver, lean_expected = lvectors.result()
        need(driver.read_bytes() == lean_driver.read_bytes() and expected.read_bytes() == lean_expected.read_bytes(),
             "Lean and Quint generated different evaluator inputs or rows")
        rows, owners = read_rows(expected, driver, procedures)
        for name, oracle in ORACLES.items():
            need(all(rows[i] == oracle for i in owners[name]), f"{name}: expected {oracle}")
        faults = {row for row in rows.values() if row.startswith("F:")}
        need(faults == {"F:Overflow model", "F:Index_OOB trap"}, f"Unexpected fault coverage {faults}")
        quint_job = pool.submit(verify_quint, qmodel, quint_suite, procedures)
        spec_job = pool.submit(verify_spec, clean)
        lean_job = pool.submit(verify_lean, clean, lean_suite, procedures)
        native_job = pool.submit(verify_native, driver, clean, rows)
        for future in (refusals, quint_job, spec_job, lean_job):
            future.result()
        native_count, native_traps = native_job.result()
        allocation = pool.submit(verify_allocation)
        mutants = [pool.submit(verify_mutant, name, clean, rows, owners, driver, lean_suite, quint_suite)
                   for name in MUTANTS]
        for future in (*mutants, allocation):
            future.result()
    elapsed = time.monotonic() - start
    need(elapsed < 120, f"Focused task exceeded 120 seconds ({elapsed:.2f}s)")
    message = (f"{len(rows)} shared evaluator/Quint/Lean vectors over {len(procedures)} procedures, "
               f"{native_count} native outputs, {native_traps} native traps, "
               f"{len(rows) - native_count - native_traps} model-only faults, "
               f"{len(REFUSALS)} refusals, {len(MUTANTS)} killed source mutants, {elapsed:.2f}s")
    log(message)
    print(message, flush=True)


if __name__ == "__main__":
    output_root = Path(subprocess.check_output([ROOT / "bin/raven", "home", "--create"], text=True, cwd=ROOT).strip())
    OUT = Path(tempfile.mkdtemp(prefix="ir-types.", dir=output_root))
    LOG = OUT / "log.txt"
    print(f"IR types log {LOG}", flush=True)
    try:
        LEAN = Path(run(["mise", "where", "github:leanprover/lean4"]).stdout.strip()) / "bin/lean"
        need(LEAN.is_file() and shutil.which("quint") and shutil.which("odin"), "Required verification tools are missing")
        main()
    except (RuntimeError, subprocess.TimeoutExpired) as error:
        log(f"FAIL: {error}\nexit 1")
        raise SystemExit(str(error)) from error
    log("exit 0")
