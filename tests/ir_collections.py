"""Differential checks of bounded local values through the production IR pipeline."""

from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "tests" / "ir_collections"
SOURCE = FIXTURES / "sample"
WITNESS_SOURCE = "witnesses.odin"
IR = ROOT / "bin" / "raven-ir"
WORKER = ROOT / ".raven" / "raven-ir"
RAVEN = ROOT / "bin" / "raven"
ADV = "--fragment=advanced"
TIMEOUT = 1800
sys.path.insert(0, str(ROOT / "scripts"))
import check_modes

WITNESSES = {
    "union_select": "R:2",
    "no_nil": "R:true",
    "union_pair": "R:0",
    "assert_fault": "F:Type_Assertion trap",
    "optional": "R:0",
    "optional_return": "S:{5} R:false",
    "strings": "R:true",
    "string_fault": "F:Slice_OOB trap",
    "unordered_tail": "R:5",
    "dynamic_reuse": "R:true",
    "append_fault": "F:Capacity_Exceeded model",
    "pop_fault": "F:Index_OOB trap",
    "wide_index_fault": "F:Index_OOB trap",
    "remove_fault": "F:Index_OOB trap",
    "map_pair": "R:0",
    "map_reuse": "R:true",
    "map_fallback": "R:9",
    "map_return": "S:{23} R:true",
    "map_fault": "F:Capacity_Exceeded model",
    "view": "R:true",
    "view_fault": "F:Index_OOB trap",
    "ordered_head": "R:5",
    "full_update": "R:8",
}
TRAPS = {
    "Type_Assertion": r"type assertion",
    "Slice_OOB": r"slice.*(indices|bounds)|bounds",
    "Index_OOB": r"bounds check failed|index.*(range|bounds)|assertion.*len\(array\)",
}
MUTANTS = {
    "ordered_head": ("\n    ordered_remove(&a, 0)", "\n    unordered_remove(&a, 0)", "7", "removalOrderTest", "orderedSafe"),
    "full_update": ("m[3] = 8", "m[1] = 8", "0", "fullMapUpdateTest", "updateSafe"),
}
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}


# A single marker identifies the operation whose diagnostic must survive lowering.
REFUSALS = {
    "bad_tag": ("UNION", "U :: union {u8, bool}\nf :: proc() -> u16 {\n    u: U = false\n    return u.(|u16)\n}"),
    "no_nil_uninitialized": ("UNION", "U :: union #no_nil {u8}\nf :: proc() {\n    |u: U\n}"),
    "union_field": ("UNION", "U :: union {u8}\nB :: struct {u: |U}"),
    "nil_binding": ("UNION", "U :: union {u8}\nf :: proc() {\n    u: U\n    switch v in u {\n    case nil: _ = |v\n    case u8: return\n    }\n}"),
    "runtime_string_addition": ("STRING", 'f :: proc() {\n    s := "a"\n    v := |s + "b"\n}'),
    "long_string": ("STRING", 'f :: proc() {\n    s := |"' + "x" * 33 + '"\n}'),
    "no_array_capacity": ("DYN_ARRAY", "f :: proc() {\n    |a := make([dynamic]u8, 0)\n}"),
    "no_map_capacity": ("MAP", "f :: proc() {\n    |m := make(map[u8]u8)\n}"),
    "missing_delete": ("MAP", "f :: proc() {\n    |m := make(map[u8]u8, 2)\n}"),
    "map_copy": ("MAP", "f :: proc() {\n    m := make(map[u8]u8, 2)\n    copy := |m\n    delete(m)\n}"),
    "use_after_delete": ("DYN_ARRAY", "f :: proc() -> u8 {\n    a := make([dynamic]u8, 0, 2)\n    delete(a)\n    return u8(len(|a))\n}"),
    "unmarked_field": ("SLICE_FIELD", "Box :: struct { xs: |[]u8 }"),
    "write_frozen": ("SLICE_FIELD", "RAVEN_SLICE_CAP :: u32(2)\nBox :: struct {xs: []u8}\nf :: proc() {\n    a := [2]u8{1,2}\n    b := Box{xs = a[:]}\n    |a[0] = 3\n}"),
    "borrow_frozen": ("SLICE_FIELD", "RAVEN_SLICE_CAP :: u32(2)\nBox :: struct {xs: []u8}\nf :: proc() {\n    a := [2]u8{1,2}\n    b := Box{xs = a[:]}\n    p := &|a[0]\n}"),
    "escape_view": ("SLICE_FIELD", "RAVEN_SLICE_CAP :: u32(2)\nBox :: struct {xs: []u8}\nf :: proc() {\n    a := [2]u8{1,2}\n    b := Box{xs = a[:]}\n    v := |b.xs\n}"),
}


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


class Commands:
    def __init__(self, path):
        self.path = path
        path.mkdir(parents=True, exist_ok=True)

    def run(self, label, args, *, expect=0, env=None):
        args = list(map(str, args))
        log = self.path / f"{label}.log"
        with log.open("w") as handle:
            print(subprocess.list2cmdline(args), file=handle, flush=True)
            try:
                result = subprocess.run(args, cwd=ROOT, env=env, stdout=subprocess.PIPE,
                                        stderr=subprocess.STDOUT, text=True, timeout=TIMEOUT)
            except subprocess.TimeoutExpired as error:
                handle.write(error.stdout.decode(errors="replace") if error.stdout else "")
                print(f"\nTimed out after {TIMEOUT} seconds", file=handle)
                raise
            handle.write(result.stdout)
            print(f"\nExit {result.returncode}", file=handle)
        if expect is None:
            require(result.returncode != 0, f"{label} unexpectedly passed: {log}")
        else:
            require(result.returncode == expect, f"{label} exited {result.returncode}, expected {expect}: {log}")
        return result.stdout


def check_source(commands, source):
    commands.run("odin-check", ["odin", "check", source, "-vet", "-no-entry-point"])
    commands.run("ir-check", [IR, "check", ADV, source])


def extract(commands, backend, source, module, dest):
    if dest.exists():
        commands.run(f"prior-{backend}", [IR, f"check-{backend}", ADV, "--module", module, source, dest])
    commands.run(f"extract-{backend}", [IR, f"extract-{backend}", ADV, "--module", module, source, "-o", dest])
    commands.run(f"fresh-{backend}", [IR, f"check-{backend}", ADV, "--module", module, source, dest])


def lean_extract(commands, source):
    model = commands.path / "Collections.lean"
    extract(commands, "lean", source, "Collections", model)
    lean_env = dict(os.environ, LEAN_PATH=str(commands.path))
    distribution = commands.run("lean-toolchain", ["mise", "where", "github:leanprover/lean4"]).strip()
    lean = [Path(distribution) / "bin" / "lean", "-DwarningAsError=true", f"--root={commands.path}"]
    commands.run("compile", [*lean, "-o", model.with_suffix(".olean"), model], env=lean_env)
    return lean, lean_env


def prove(commands, lean, env, broken=None):
    proof = commands.path / "CollectionsProofs.lean"
    shutil.copyfile(FIXTURES / proof.name, proof)
    output = commands.run("proofs", [*lean, proof], env=env, expect=1 if broken else 0)
    source = proof.read_text()
    theorems = ("ordered_head", "full_update", "bounded_append", "bounded_insert")
    for name in theorems:
        line = next(i for i, text in enumerate(source.splitlines(), 1) if text.startswith(f"theorem {name} "))
        if name == broken:
            errors = re.findall(r"CollectionsProofs\.lean:(\d+):\d+: error: ([^\n]*)", output)
            require(len(errors) == 1 and int(errors[0][0]) == line
                    and errors[0][1] == "Tactic `decide` proved that the proposition"
                    and re.search(r"^is false$", output, re.MULTILINE),
                    f"expected one reduction failure at {name}: {commands.path / 'proofs.log'}")
        else:
            report = re.search(rf"'{name}' depends on axioms: \[([^\]]*)\]", output)
            axiom_free = f"'{name}' does not depend on any axioms" in output
            require(axiom_free or report and set(filter(None, map(str.strip, report[1].split(",")))) <= ALLOWED_AXIOMS,
                    f"missing or unexpected axiom report for {name}: {commands.path / 'proofs.log'}")


def generate(commands, backend, module, dest):
    driver = commands.path / "driver"
    extra = ["--import", module] if backend == "lean" else []
    commands.run("vectors", [IR, f"{backend}-vectors", ADV, "--module", module, *extra,
                             "--seed", "3", "--count", "4", "--native", driver,
                             "--native-import", "collection_sample:sample", SOURCE, "-o", dest])
    return driver


def build_native(commands, label, source, collection, mode):
    flags = [f"-collection:collection_sample={collection}"]
    commands.run(f"{label}-check", ["odin", "check", source, "-vet", *flags])
    binary = commands.path / label
    commands.run(f"{label}-build", ["odin", "build", source, *flags, f"-o:{mode}", f"-out:{binary}"])
    return binary


def native_vectors(commands, driver):
    expected = driver.with_suffix(".expected").read_text().splitlines()
    require(len(expected) == len(WITNESSES) * 6, "missing vectors")
    for row, line in enumerate(expected):
        index, _, outcome = line.partition(" ")
        require(index == str(row), f"nonconsecutive native vector ID: {line}")
        position = row % 6
        name = list(WITNESSES)[row // 6]
        if position == 0:
            require(outcome == WITNESSES[name], f"{name} disagrees with independent row: {line}")
        if name == "union_select" and position in (1, 2):
            require(outcome == ("R:0" if position == 1 else "R:3"), f"wrong union arm: {line}")
        if name == "map_fallback" and position == 1:
            require(outcome == "R:0", f"present zero incorrectly selected map fallback: {line}")
        if name == "map_return" and position == 1:
            require(outcome == "S:{5} R:false", f"map miss did not return before the second write: {line}")
    for mode in check_modes.modes():
        binary = build_native(commands, f"native-{mode}", commands.path / "driver_pkg", FIXTURES, mode)
        actual = commands.run(f"native-{mode}-all", [binary, "all"]).splitlines()
        require(actual == [row for row in expected if " F:" not in row], f"native outputs differ: {commands.path}")
        for line in expected:
            if line.endswith(" trap"):
                index, fault, _ = line.split()
                log = commands.run(f"native-{mode}-trap-{index}", [binary, index], expect=None)
                require("survived" not in log and re.search(TRAPS[fault[2:]], log, re.IGNORECASE),
                        f"row {index} did not fail with {fault}: {log}")


def verify_apalache(commands, spec, properties, *, mutant=False):
    output = commands.run("apalache", [RAVEN, "quint", "verify", spec, "--backend", "apalache",
                                       "--max-steps", "1", "--invariants", *properties],
                          expect=1 if mutant else 0)
    if mutant:
        require(re.search(r"State 1: state invariant 0 (is )?(violated|does not hold)", output, re.IGNORECASE)
                and "counterexample" in output.lower(),
                f"Apalache did not refute {properties[0]} in the post-state: {commands.path / 'apalache.log'}")
    else:
        require("State 1: state invariant 1 holds." in output and "No violation found" in output,
                f"Apalache did not check both post-state properties: {commands.path / 'apalache.log'}")


def run_quint(commands):
    extract(commands, "quint", SOURCE, "collections", commands.path / "collections.qnt")
    vectors = commands.path / "collections_vectors.qnt"
    driver = generate(commands, "quint", "collections", vectors)
    spec = commands.path / "collections_spec.qnt"
    shutil.copyfile(FIXTURES / spec.name, spec)
    shutil.copyfile(FIXTURES / "collections_laws.qnt", commands.path / "collections_laws.qnt")
    # Quint starts a Rust evaluator for each run. Import and execute all
    # generated vector runs and independent assertions in a single run.
    runs = re.findall(r"(?m)^  run (vec_\w+) =", vectors.read_text())
    require(runs == [f"vec_{name}_0" for name in WITNESSES], "generated Quint runs changed")
    suite = commands.path / "collections_suite.qnt"
    checks = ", ".join([*runs, "removalOrderTest", "fullMapUpdateTest", "capacityFaultsTest"])
    suite.write_text(
        'module collections_suite {\n'
        '  import collections_vectors.* from "./collections_vectors"\n'
        '  import collections_spec.* from "./collections_spec"\n'
        '  import collections_laws.* from "./collections_laws"\n'
        f'  run allCasesTest = all {{ {checks} }}\n'
        '}\n'
    )
    output = commands.run("rust-vectors", ["quint", "test", "--backend", "rust", "--seed", "3",
                                          "--match", "^allCasesTest$", suite])
    require("ok allCasesTest passed 1 test(s)" in output, "Rust evaluator did not run the collection suite")
    (commands.path / "driver_pkg").mkdir()
    shutil.copyfile(driver.with_suffix(".odin"), commands.path / "driver_pkg" / "main.odin")
    native_vectors(commands, driver)
    if check_modes.controls():
        laws = Commands(commands.path / "bounded-laws")
        spec = extract_laws(laws, SOURCE)
        verify_apalache(laws, spec, ["orderedSafe", "updateSafe"])
    return driver


def run_lean(commands):
    lean, env = lean_extract(commands, SOURCE)
    vectors = commands.path / "CollectionsVectors.lean"
    driver = generate(commands, "lean", "Collections", vectors)
    commands.run("lean-vectors", [*lean, vectors], env=env)
    prove(commands, lean, env)
    (commands.path / "driver_pkg").mkdir()
    shutil.copyfile(driver.with_suffix(".odin"), commands.path / "driver_pkg" / "main.odin")
    native_vectors(commands, driver)
    return driver


def extract_laws(commands, source):
    # This file belongs to the same positive package. Its two standalone
    # procedures let the model checker translate just the relevant state laws.
    extract(commands, "quint", source / WITNESS_SOURCE, "collections", commands.path / "collections.qnt")
    spec = commands.path / "collections_laws.qnt"
    shutil.copyfile(FIXTURES / spec.name, spec)
    return spec


def mutation(commands, name, source_text):
    before, after, native_expected, quint_test, invariant = MUTANTS[name]
    source = commands.path / "sample"
    shutil.copytree(SOURCE, source)
    (source / WITNESS_SOURCE).write_text(source_text.replace(before, after, 1))
    check_source(commands, source)
    spec = extract_laws(commands, source)
    output = commands.run("rust-mutant", ["quint", "test", "--backend", "rust", "--seed", "3",
                                          "--match", quint_test, spec], expect=1)
    require(quint_test in output and "1 failed" in output and "[QNT508]: Assertion failed" in output,
            f"unrelated Quint failure: {commands.path / 'rust-mutant.log'}")
    verify_apalache(commands, spec, [invariant], mutant=True)
    lean, env = lean_extract(commands, source)
    prove(commands, lean, env, broken=name)
    for mode in check_modes.modes():
        binary = build_native(commands, f"oracle-{mode}", FIXTURES / "oracle", commands.path, mode)
        actual = commands.run(f"oracle-{mode}-mutant", [binary, name]).strip()
        require(actual == native_expected, f"wrong native mutation outcome for {name}: {actual}")


def check_refusals(commands):
    for name, (diagnostic, body) in REFUSALS.items():
        text = "package refused\n" + body + "\n"
        prefix, suffix = text.split("|")
        line = prefix.count("\n") + 1
        column = len(prefix.rpartition("\n")[2]) + 1
        path = commands.path / (name + ".odin")
        path.write_text(prefix + suffix)
        report = commands.run(f"refuse-{name}", [WORKER, "check", ADV, path], expect=1)
        require(f"{path.name}:{line}:{column}: error[E_{diagnostic}]" in report,
                f"wrong refusal for {name}: {commands.path / f'refuse-{name}.log'}")
        require("E_INTERNAL" not in report, f"internal failure for {name}")


def run_evaluator(commands):
    check_source(commands, SOURCE)
    check_refusals(commands)
    commands.run("core-refusal", [IR, "check", "--fragment=core", SOURCE], expect=1)
    for mode in ("dump", "obligations"):
        first = commands.run(mode, [IR, mode, ADV, SOURCE])
        second = commands.run(f"{mode}-repeat", [IR, mode, ADV, SOURCE])
        require(bool(first) and first == second, f"unstable {mode}")
        if mode == "obligations":
            require("Tag_Matches" in first and "Capacity_Available" in first, "missing bounded obligations")
    adv_flags = ["-collection:raven=tests/parity_native", "-collection:advc=tests/adv_corpus",
                 "-custom-attribute:raven_checked,raven_wrap", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
    commands.run("test-package-check", ["odin", "check", "ir/adv_tests", "-no-entry-point", *adv_flags])
    for mode in check_modes.modes():
        commands.run(f"test-package-{mode}", ["odin", "test", "ir/adv_tests", *adv_flags, f"-o:{mode}",
                     f"-out:{commands.path / f'unit-{mode}'}", "--", "-tests:collections_rollback,collections_allocation_refusals"])
        binary = build_native(commands, f"oracle-{mode}", FIXTURES / "oracle", FIXTURES, mode)
        actual = commands.run(f"oracle-{mode}-capacity", [binary, "capacity"])
        require(actual.splitlines() == ["array true true", "map true true true", "growth 2 3"], actual)
        for name in MUTANTS:
            result = commands.run(f"oracle-{mode}-{name}", [binary, name]).strip()
            require("R:" + result == WITNESSES[name], f"native baseline changed for {name}")


def main():
    path = Path(tempfile.mkdtemp(prefix="ir-collections-", dir=ROOT / ".raven")).resolve(strict=True)
    print(f"Collections evidence: {path}", flush=True)
    source_text = (SOURCE / WITNESS_SOURCE).read_text()
    for name, (before, _, _, _, _) in MUTANTS.items():
        require(source_text.count(before) == 1, f"source mutation anchor changed for {name}")
    with ThreadPoolExecutor(max_workers=3) as pool:
        quint = pool.submit(run_quint, Commands(path / "quint"))
        lean = pool.submit(run_lean, Commands(path / "lean"))
        evaluator = pool.submit(run_evaluator, Commands(path / "evaluator"))
        drivers = quint.result(), lean.result()
        evaluator.result()
        for suffix in (".odin", ".expected"):
            require(drivers[0].with_suffix(suffix).read_bytes() == drivers[1].with_suffix(suffix).read_bytes(),
                    "Quint and Lean generated different native calls or expected results")
        if check_modes.controls():
            jobs = [pool.submit(mutation, Commands(path / name), name, source_text) for name in MUTANTS]
            for job in jobs:
                job.result()
    print(f"Passed {len(WITNESSES) * 6} vectors per backend, independent properties, and native checks", flush=True)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, subprocess.TimeoutExpired) as error:
        sys.exit(str(error))
