"""Check scoped cleanup and owned memory against Odin, Quint, Veil and Lean."""

from __future__ import annotations

import concurrent.futures
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from _lean_path import pin_lean_path

ROOT = Path.cwd()
SOURCE = ROOT / "tests/ir_memory"
FIXTURE = SOURCE / "fixture"
RAVEN = ROOT / "bin/raven"
IR = ROOT / "bin/raven-ir"
LEAN = ROOT / "bin/raven-lean"
ADV = "--fragment=advanced"
SPEC = "-collection:raven=tests/parity_native"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
TIMEOUT = 1800

FAULTS = {
    "dead_read": "Use_After_Free",
    "dead_write": "Use_After_Free",
    "dead_resize": "Use_After_Free",
    "double_release": "Double_Free",
    "double_delete": "Double_Free",
    "leak_return": "Memory_Leak",
    "leak_exit": "Memory_Leak",
    "null_read": "Null_Deref",
    "negative_index": "Index_OOB",
    "past_end": "Index_OOB",
    "too_large": "Capacity_Exceeded",
    "failed_callee": "Use_After_Free",
}
SUCCESS = {
    "cleanup": "S:{321} R:3",
    "cleanup_void": "S:{321}",
    "iteration_cleanup": "S:{129}",
    "released": "S:{42} R:7",
    "nested": "S:{421} R:7",
    "slice_cells": "R:13",
    "resize_cells": "R:5003",
    "empty": "R:0",
}
REFUSALS = {
    "raw_pointer": ("E_RAW_POINTER", "p := new(u32); q := rawptr(p); _ = q"),
    "arithmetic": ("Cannot convert untyped value", "p := new(u32); q := p + 1; _ = q"),
    "reslice": ("E_BORROW_ESCAPE", "p := make([]u32, 1); q := p[:]; _ = q"),
    "allocator": ("E_HEAP_ALLOC", "p := new(u32, context.allocator); free(p)"),
    "explicit_error": ("E_HEAP_ALLOC", "p, err := new(u32); _ = err; free(p)"),
    "resize_slice": ("No procedures or ambiguous call", "p := make([]u32, 1); resize(&p, 2)"),
    "nested_read": ("E_BORROW_ESCAPE", "p := make([]u32, 1); x := false && p[0] == 1; _ = x"),
    "nested_defer": ("E_DEFER", "x: u32; defer { defer x = 1 }"),
    "deferred_decl": ("E_DEFER", "defer { x: u32 }"),
    "deferred_jump": ("cannot be used within a defer statement", "defer { return }"),
    "owner_cap": ("E_HEAP_ALLOC", "\n".join(f"p{i} := new(u32); free(p{i})" for i in range(9))),
}

TOP_LEVEL_REFUSALS = {
    "escaped_return": ("E_BORROW_ESCAPE", "f :: proc() -> ^u32 { p := new(u32); return p }"),
    "capture": ("Undeclared name: p", "f :: proc() { p := new(u32); c := proc() -> u32 { return p^ }; free(p) }"),
    "foreign_allocator": ("E_FOREIGN", 'foreign import libc "system:c"\n'
                          "foreign libc { alloc :: proc(n: u32) -> rawptr --- }"),
    "scoped_borrow": ("E_DEFER", "f :: proc() { x: u32; p := &x; defer x = 1; p^ = 7 }"),
    "transitive_slice": ("E_BORROW_ESCAPE", "cleanup :: proc() -> u32 { x: u32; defer x = 1; return x }\n"
                         "f :: proc(a: []u32) { a[0] = cleanup() }"),
    "owned_address": ("E_RAW_POINTER", "f :: proc() { p := new(u32); alias := &p^; alias^ = 7; free(p) }"),
    "nested_pointer": ("E_HEAP_ALLOC", "f :: proc() { p := new(^u32); free(p) }"),
}


def require(condition, detail):
    if not condition:
        raise RuntimeError(detail)


def run(directory, name, argv, *, codes=(0,), env=None, cwd=ROOT):
    log = directory / f"{name}.log"
    command = [str(part) for part in argv]
    start = time.monotonic()
    with log.open("w", encoding="utf-8") as stream:
        stream.write(shlex.join(command) + "\n")
        stream.flush()
        try:
            result = subprocess.run(command, cwd=cwd, stdout=stream, stderr=subprocess.STDOUT,
                                    timeout=TIMEOUT, env=env, check=False)
        except (OSError, subprocess.TimeoutExpired) as error:
            stream.write(f"\ncommand failed: {error}\n")
            raise
        stream.write(f"\nexit {result.returncode} ({time.monotonic() - start:.2f}s)\n")
    body = log.read_text().split("\n", 1)[1].rsplit("\nexit ", 1)[0].strip()
    require(result.returncode in codes, f"{name}: exit {result.returncode}, see {log}\n{body[-3000:]}")
    return result.returncode, body


def generate(directory, fixture, backend):
    module, file = ("memory_model", "memory_model.qnt") if backend == "quint" else ("MemoryModel", "MemoryModel.lean")
    output = directory / file
    args = [ADV, fixture, "--module", module]
    run(directory, f"extract-{backend}", [IR, f"extract-{backend}", *args, "-o", output])
    run(directory, f"fresh-{backend}", [IR, f"check-{backend}", *args, output])
    require("assumes Allocator_Succeeds" in output.read_text(), f"missing allocator assumption in {output}")
    return module


def native_build(directory, name, package, fixture_root, *, tests=()):
    binary = directory / name
    args = [SPEC, f"-collection:memory={fixture_root}"]
    if tests:
        args.extend([ATTR, "-collection:advc=tests/adv_corpus", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"])
    check_flags = ["-no-entry-point"] if tests else ["-vet"]
    run(directory, f"{name}-check", ["odin", "check", package, *check_flags, *args])
    cmd = ["odin", "test" if tests else "build", package, "-o:none", f"-out:{binary}", *args]
    if tests:
        cmd.extend(["--", "-tests:" + ",".join(tests)])
    run(directory, f"{name}-" + ("run" if tests else "build"), cmd)
    return binary


def refusal_checks(directory):
    cases = directory / "refusals"
    cases.mkdir()
    procedures = {
        name: (diagnostic, f"f :: proc() {{\n{statements}\n}}")
        for name, (diagnostic, statements) in REFUSALS.items()
    }
    for name, (diagnostic, declarations) in (procedures | TOP_LEVEL_REFUSALS).items():
        source = cases / f"{name}.odin"
        source.write_text(f"package refusal\n{declarations}\n")
        _, result = run(directory, name, [IR, "check", ADV, source], codes=(1,))
        expected = f"[{diagnostic}]" if diagnostic.startswith("E_") else diagnostic
        require(expected in result, f"{name}: expected {diagnostic}, got {result}")
    accepted = {
        "copy": "f :: proc() { p := new(u32); q := p; free(q) }",
        "rebind": "f :: proc() { p := new(u32); p = nil }",
        "owned_argument": "read :: proc(p: ^u32) -> u32 { return p^ }\n"
                          "f :: proc() -> u32 { p := new(u32); defer free(p); return read(p) }",
        "owned_field": "Box :: struct { pointer: ^u32 }\n"
                       "f :: proc() { p := new(u32); b := Box{p}; free(b.pointer) }",
    }
    for name, declarations in accepted.items():
        source = cases / f"{name}.odin"
        source.write_text(f"package shared\n{declarations}\n")
        run(directory, name, [IR, "check", ADV, source])
    output = cases / "rebind_vectors.qnt"
    run(directory, "rebind-leak", [IR, "quint-vectors", ADV, cases / "rebind.odin",
                                  "--count", "1", "--seed", "17", "-o", output])
    require('.fault == "Memory_Leak"' in output.read_text(), "rebind lost a live allocation")
    for name, diagnostic in (("effects_alloc", "E_HEAP_ALLOC"), ("effects_defer_using_context", "E_DEFER")):
        source = ROOT / "tests/ir_corpus/invalid" / f"{name}.odin"
        _, result = run(directory, name, [IR, "check", "--fragment=core", source], codes=(1,))
        require(f"[{diagnostic}]" in result, f"changed core diagnostic for {name}: {result}")
    _, obligations = run(directory, "obligations", [IR, "obligations", ADV, FIXTURE])
    for kind in ("Allocator_Succeeds", "Within_Capacity", "Non_Null", "Live_Access",
                 "Live_Release", "Index_In_Bounds", "No_Leak"):
        require(f": {kind} " in obligations, f"no {kind} obligation")
    for proc, count in (("released", 4), ("resize_cells", 4), ("dead_resize", 3)):
        require(obligations.count(f"Allocator_Succeeds {proc} (") == count,
                f"wrong allocator obligation count for {proc}")


def lean_contract(directory, *, fails=None):
    env = {**os.environ, "LEAN_PATH": str(directory)}
    model = directory / "MemoryModel.lean"
    run(directory, "compile-lean", ["lean", "-DwarningAsError=true", "-o",
                                   "MemoryModel.olean", model.name], env=env, cwd=directory)
    run(directory, "audit-model", [LEAN, "audit-file", "defs", model.name], env=env, cwd=directory)
    contracts = directory / "MemoryProofs.lean"
    shutil.copyfile(SOURCE / contracts.name, contracts)
    _, result = run(directory, "prove", [LEAN, "prove", contracts.name], codes=(1,) if fails else (0,),
                    env=env, cwd=directory)
    if fails:
        theorem_line = next(i for i, line in enumerate(contracts.read_text().splitlines(), 1)
                            if line.startswith(f"theorem {fails} "))
        errors = [line for line in result.splitlines() if "error:" in line]
        require(errors and all(
            (match := re.search(r"MemoryProofs\.lean:(\d+):\d+: error: (.*)", line))
            and theorem_line <= int(match[1]) <= theorem_line + 2
            and ("rfl" in match[2] or "not definitionally equal" in match[2])
            for line in errors
        ), f"{fails}: unexpected proof failure\n{result}")
    return env


def check_lean_vectors(directory, output):
    env = lean_contract(directory)
    run(directory, "lean-vectors", ["lean", "-DwarningAsError=true", output.name], env=env, cwd=directory)


def veil(directory, invariant, *, violation=False):
    spec = directory / "memory_spec.qnt"
    _, result = run(directory, f"veil-{invariant}", [RAVEN, "quint", "verify", spec, "--backend",
                    "veil", "--invariant", invariant, "--max-steps", "2", "--verbosity", "2"],
                    codes=(1,) if violation else (0,))
    if not violation:
        require("[Veil] Explored 21 states and 45 transitions, with a diameter of 2." in result
                and "No violation found" in result,
                f"{invariant}: missing Veil verdict\n{result}")
        return
    require("[violation] Found an issue" in result and "found a counterexample" in result,
            f"{invariant}: missing Veil counterexample\n{result}")
    witnesses = {
        "unreachableSuccess": ('release', '', 42, 7),
        "unreachableFault": ('read', 'Use_After_Free', None, 0),
        "cleanupOrder": ('cleanup', '', 312, 3),
        "releasedOk": ('release', 'Memory_Leak', None, 0),
    }
    operation, fault, digit, returned = witnesses[invariant]
    states = re.findall(r"\[State \d+\]\s*\{(.*?)\n\}", result, flags=re.DOTALL)
    require(len(states) == 2, f"{invariant}: missing one-step counterexample\n{result}")
    actual = states[-1]
    previous = re.search(r"previous: \{ digit: (\d+) \}", actual)
    require(previous is not None, f"{invariant}: missing previous state\n{result}")
    expected_digit = previous[1] if digit is None else str(digit)
    fields = (f'operation: "{operation}"', f'fault: "{fault}"',
              f'current: {{ digit: {expected_digit} }}', f'returned: {returned},')
    require(all(field in actual for field in fields), f"{invariant}: wrong counterexample\n{result}")


def vectors(directory, backend, module):
    native = directory / "native"
    native.mkdir(exist_ok=True)
    output = directory / ("memory_vectors.qnt" if backend == "quint" else "LeanVectors.lean")
    args = ["--import", module] if backend == "lean" else []
    run(directory, f"{backend}-generate-vectors", [IR, f"{backend}-vectors", ADV, FIXTURE, "--module",
        module, *args, "--count", "2", "--seed", "17", "--native", native / backend,
        "--native-import", "memory:fixture", "-o", output])
    return output


def reference(name, state, arg):
    if name == "push_digit":
        return "S:{%d}" % ((state * 10 + arg) % (1 << 32))
    if name == "late_operand":
        return "S:{0}" if arg else "S:{7}"
    if name == "branch_slots":
        return "R:5" if arg else "R:9"
    return SUCCESS[name]


def compare_vectors(directory, quint, lean):
    oracle = control_output(directory, SOURCE, cleanup=321, live=0)
    native = directory / "native"
    q_driver = (native / "quint.odin").read_text()
    q_expected = (native / "quint.expected").read_text()
    require(q_driver == (native / "lean.odin").read_text()
            and q_expected == (native / "lean.expected").read_text(),
            "native inputs or evaluator results differ across backend vector suites")

    # Use source-independent vector call inputs. Refuse any unsafe ID in the
    # generated batch before compiling or executing it.
    rows = quint.read_text()
    calls = re.findall(
        r"^\s*(?:and )?(\w+)(?:\((?:\{ digit: (\d+) \}(?:, )?)?([^)]*)\))?"
        r"(?:\.fault == \"\w+\"| == \{ )", rows, re.MULTILINE,
    )
    require(len(calls) == len(q_expected.splitlines()) == 72
            and lean.read_text().count("\n#guard ") == 72, "incomplete backend vector coverage")
    expected_native = []
    expected_faults = []
    oracle_args = []
    for vector_id, (name, digit, operand) in enumerate(calls):
        number = int(operand) if operand.isdecimal() else int(operand == "true")
        if name in FAULTS or name == "first_fault":
            fault = FAULTS.get(name) or ("Double_Free" if number else "Div_By_Zero")
            expected_faults.append(f"{vector_id} F:{fault} model")
            oracle_args.extend([name, digit, str(number)])
        else:
            expected_native.append(f"{vector_id} {reference(name, int(digit or 0), number)}")

    require(len(expected_faults) == 39 and len(expected_native) == 33, "wrong vector split")
    require(q_expected.splitlines() == expected_faults + expected_native,
            "evaluator vector IDs and results differ from the independent answers")
    batch = q_driver.split('if os.args[1] == "all" {', 1)[1].split("return", 1)[0]
    ids = re.findall(r"v_(\d+)\(\)", batch)
    names = dict(re.findall(r"^v_(\d+) :: proc\(\) \{ // (\w+)$", q_driver, re.M))
    require(ids == [row.split()[0] for row in expected_native]
            and set(names) == set(ids)
            and all(names[index] == calls[int(index)][0] for index in ids),
            "native driver includes an unsafe or mismatched call")

    # The generated drivers are byte-identical. Compile one for both suites.
    (native / "lean.odin").unlink()
    binary = native_build(directory, "native-vectors", native, SOURCE)
    _, actual = run(directory, "native-results", [binary, "all"])
    require(actual.splitlines() == expected_native, f"native success mismatch\n{actual}")
    _, checked = run(directory, "checked-faults", [oracle, "checked", *oracle_args])
    expected_checked = [
        f"{name} {row.split()[1]} S:{{{digit}}}"
        for row, (name, digit, _) in zip(expected_faults, calls[:len(expected_faults)])
    ]
    require(checked.splitlines() == expected_checked, f"checked native fault mismatch\n{checked}")
    for direction in ("negative", "past-end"):
        _, trap = run(directory, f"native-bounds-{direction}", [oracle, "bounds", direction],
                      codes=(-signal.SIGABRT, -signal.SIGTRAP, -signal.SIGILL, 1))
        index = -1 if direction == "negative" else 1
        require(f"Bounds check failed: {index} is out of range 0..<1" in trap,
                f"wrong native trap\n{trap}")


def control_output(directory, fixture_root, *, cleanup, live):
    oracle = native_build(directory, "oracle", SOURCE / "oracle", fixture_root)
    _, actual = run(directory, "native-controls", [oracle, "controls"])
    require(actual.splitlines() == [f"cleanup {cleanup} 3", f"release 42 7 allocations 2 live {live}"],
            f"wrong native control output\n{actual}")
    return oracle


def baseline_vectors(directory, backend):
    return vectors(directory, backend, generate(directory, FIXTURE, backend))


def check_quint_vectors(directory, output):
    names = re.findall(r"^  run (vec_\w+) =", output.read_text(), re.MULTILINE)
    require(len(names) == len(set(names)) == 24, "incomplete Quint vector groups")
    # Import the generated runs so Quint starts the Rust evaluator once.
    batch = directory / "memory_vector_batch.qnt"
    batch.write_text(
        'module memory_vector_batch {\n'
        '  import memory_model_vectors.* from "./memory_vectors"\n'
        '  run all_vectors = all {\n    ' + ",\n    ".join(names) + "\n  }\n}\n"
    )
    _, result = run(directory, "quint-vectors",
                    ["quint", "test", batch, "--backend", "rust", "--match", "^all_vectors$"])
    require("ok all_vectors passed 1 test(s)" in result, "Quint did not run the vector batch")


def veil_model(root, fixture):
    directory = root / "veil"
    package = directory / "fixture"
    package.mkdir(parents=True)
    # Both files are also compiled in the full native fixture. Mutant runs
    # copy from their own modified source, before extraction or freshness checks.
    for name in ("fault_contract.odin", "memory_contract.odin"):
        shutil.copyfile(fixture / name, package / name)
    generate(directory, package, "quint")
    shutil.copyfile(SOURCE / "memory_spec.qnt", directory / "memory_spec.qnt")
    return directory


def prepare_mutant(root, variant, old, new):
    directory = root / variant
    fixture = directory / "fixture"
    shutil.copytree(FIXTURE, fixture)
    source = fixture / "memory_contract.odin"
    text = source.read_text()
    require(text.count(old) == 1, f"{variant}: expected one mutation anchor")
    source.write_text(text.replace(old, new, 1))
    return directory


def mutant_veil(directory, invariant):
    veil(veil_model(directory, directory / "fixture"), invariant, violation=True)


def mutant_lean(directory, theorem):
    generate(directory, directory / "fixture", "lean")
    lean_contract(directory, fails=theorem)


def mutant_evaluator(directory, procedure, observed):
    fixture = directory / "fixture"
    module = generate(directory, fixture, "quint")
    vector_file = directory / "mutation_vectors.qnt"
    run(directory, "mutant-evaluator", [IR, "quint-vectors", ADV, fixture, "--module", module,
                                       "--count", "2", "--seed", "17", "-o", vector_file])
    emitted = vector_file.read_text()
    block = emitted.split(f"// {procedure}:", 1)[1].split(") }", 1)[0]
    require(block.count(observed) == 3, f"{directory.name}: missed expected evaluator change")


def main():
    if sys.version_info[:2] != (3, 13):
        command = ["mise", "exec", "--", "python3", "-B", __file__, "--pinned-python"]
        require("--pinned-python" not in sys.argv, "mise did not select Python 3.13")
        os.execvp(command[0], command)
    start = time.monotonic()
    directory = Path(tempfile.mkdtemp(prefix="ir-memory-", dir=ROOT / ".raven")).resolve(strict=True)
    print(f"memory verification logs: {directory}", flush=True)
    _, distribution = run(directory, "lean-toolchain", ["mise", "where", "github:leanprover/lean4"])
    pin_lean_path(os.environ, distribution, ROOT)
    run(directory, "existing-quint", [IR, "check-quint", "examples/bounded_layout", "specs/extracted/bounded_layout.qnt"])
    run(directory, "existing-lean", [IR, "check-lean", "ir/kernel", "--module", "IrKernel", "proofs/self/IrKernelExtracted.lean"])
    run(directory, "native-fixture-check", ["odin", "check", FIXTURE, "-vet", "-no-entry-point", SPEC])
    run(directory, "ir-check", [IR, "check", ADV, FIXTURE])
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as workers:
        submit = workers.submit
        veil_model_path = submit(veil_model, directory, FIXTURE)
        quint_path = submit(baseline_vectors, directory, "quint")
        lean_path = submit(baseline_vectors, directory, "lean")
        model = veil_model_path.result()
        baseline = [submit(veil, model, "safe")]
        quint = quint_path.result()
        baseline.append(submit(check_quint_vectors, directory, quint))
        lean = lean_path.result()
        baseline.extend((
            submit(check_lean_vectors, directory, lean),
            submit(native_build, directory, "unit", "ir/adv_tests", SOURCE,
                   tests=("memory_faults_preserve_caller", "memory_host_refusal_is_not_a_fault",
                          "memory_refused_lowering_is_not_published", "memory_frame_storage_released",
                          "scalar_defer_uses_advanced_backend")),
            submit(veil, model, "unreachableSuccess", violation=True),
            submit(veil, model, "unreachableFault", violation=True),
            submit(compare_vectors, directory, quint, lean),
            submit(refusal_checks, directory),
        ))
        for completed in concurrent.futures.as_completed(baseline):
            completed.result()

        order = prepare_mutant(directory, "order", "defer push_digit(s, 1)\n    defer push_digit(s, 2)",
                               "defer push_digit(s, 2)\n    defer push_digit(s, 1)")
        leak = prepare_mutant(directory, "leak", "    defer free(a)\n    b := new(u32)", "    b := new(u32)")
        mutants = (
            submit(mutant_veil, order, "cleanupOrder"),
            submit(mutant_veil, leak, "releasedOk"),
            submit(mutant_lean, order, "cleanup_order"),
            submit(mutant_lean, leak, "released_ok"),
            submit(control_output, order, order, cleanup=312, live=0),
            submit(control_output, leak, leak, cleanup=321, live=1),
            submit(mutant_evaluator, order, "cleanup", 'st: { digit: 312 }, ret: 3, fault: ""'),
            submit(mutant_evaluator, leak, "released", '.fault == "Memory_Leak"'),
        )
        for completed in concurrent.futures.as_completed(mutants):
            completed.result()
    elapsed = time.monotonic() - start
    require(elapsed < 120, f"memory verification took {elapsed:.2f}s (budget 120s)")
    print(f"memory verification passed in {elapsed:.2f}s: 33 native calls, 39 checked faults, "
          f"72 vectors per backend, 5 audited theorems, 2 source mutants")


if __name__ == "__main__":
    main()
