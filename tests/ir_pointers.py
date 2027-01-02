"""Compare shared pointer lowering with independent Odin, Quint and Lean contracts."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import time

from _lean_path import pin_lean_path
from ir_memory import ADV, ATTR, IR, LEAN, RAVEN, ROOT, require, run

SOURCE = ROOT / "tests/ir_pointers"
FIXTURE = SOURCE / "fixture"
MODEL_SOURCE = "model_contract.odin"
COLLECTION = "pointers:fixture"
COUNT = 3

SUCCESS = {
    "alias_effect": None,
    "linked_write": "S:{42,4,12,true} R:12",
    "alias_checks": None,
    "linked_cycle": "S:{42,4,12,true} R:12",
    "linked_heap": "R:12",
    "stack_alias": "R:19",
    "stack_address_argument": "R:7",
    "deferred_rebind": "R:12",
}
FAULTS = {
    "dead_alias": "Use_After_Free",
    "null_link": "Null_Deref",
    "double_free": "Double_Free",
    "dead_helper": "Use_After_Free",
    "dead_write": "Use_After_Free",
    "null_chain": "Null_Deref",
    "null_explicit": "Null_Deref",
    "double_free_field": "Double_Free",
    "stale_next": "Use_After_Free",
    "lost_reference": "Memory_Leak",
}

QUINT_STATE = r"\{ digit: (\d+), left: (\d+), right: (\d+), linked: (true|false) \}"
LEAN_STATE = (r"\(\{ digit := \((\d+) : UInt32\), left := \((\d+) : UInt32\), "
              r"right := \((\d+) : UInt32\), linked := (true|false) \} : PointerModel.State\)")
FIXED = r"(?:true|false)"
RESULT = r"(?:(?:st: " + QUINT_STATE + r", )?ret: (\d+), fault: \"\")"


@dataclass(frozen=True)
class Row:
    name: str
    state: tuple[str, ...]
    same: str | None


def reference(row):
    if row.name in ("alias_effect", "alias_checks"):
        require(row.same in ("true", "false"), f"missing Boolean input: {row}")
        return "S:{42,7,8,true} R:" + ("7" if row.same == "true" else "8")
    return SUCCESS[row.name]


def extract(directory, fixture, backend, *, fresh=True):
    module, name = ("pointer_model", "pointer_model.qnt") if backend == "quint" else ("PointerModel", "PointerModel.lean")
    output = directory / name
    args = [ADV, fixture, "--module", module]
    run(directory, f"extract-{backend}", [IR, f"extract-{backend}", *args, "-o", output])
    if fresh:
        run(directory, f"fresh-{backend}", [IR, f"check-{backend}", *args, output])
    require("assumes Allocator_Succeeds" in output.read_text(), f"{output}: missing allocator assumption")
    return module


def vectors(directory, fixture, backend, module):
    native = directory / backend
    native.mkdir(exist_ok=True)
    output = directory / ("pointer_vectors.qnt" if backend == "quint" else "LeanVectors.lean")
    extras = ["--import", module] if backend == "lean" else []
    run(directory, f"generate-{backend}-vectors", [IR, f"{backend}-vectors", ADV, fixture,
        "--module", module, *extras, "--count", "2", "--seed", "17", "--native", native / "vectors",
        "--native-import", COLLECTION, "-o", output])
    return output


def quint_rows(path):
    inputs = re.compile(r"^(\w+)(?:\(" + QUINT_STATE + r"(?:, (" + FIXED + r"))?\))?(.*)$")
    rows, actual = [], []
    for line in path.read_text().splitlines():
        line = line.strip().removeprefix("and ")
        if not re.match(r"\w+(?:\(| == \{)", line):
            continue
        match = inputs.fullmatch(line)
        require(match is not None, f"cannot read Quint input: {line}")
        name, *state, same, result = match.groups()
        row = Row(name, tuple(filter(None, state)), same)
        rows.append(row)
        fault = re.fullmatch(r'\.fault == "(\w+)"', result)
        if fault:
            actual.append(f"F:{fault[1]} model")
        else:
            ok = re.fullmatch(r" == \{ " + RESULT + r" \}", result)
            require(ok is not None, f"cannot read Quint outcome: {line}")
            *output_state, returned = ok.groups()
            actual.append(("S:{" + ",".join(output_state) + "} " if output_state[0] else "") +
                          f"R:{returned}")
    return rows, actual


def lean_rows(path):
    inputs = re.compile(r"^#guard \(match \(PointerModel\.(\w+)(?: " + LEAN_STATE +
                        r"(?: (" + FIXED + r"))?)?\) with \| (.*)\)$")
    rows, actual = [], []
    for line in path.read_text().splitlines():
        if not line.startswith("#guard "):
            continue
        match = inputs.fullmatch(line)
        require(match is not None, f"cannot read Lean input: {line}")
        name, *state, same, result = match.groups()
        rows.append(Row(name, tuple(filter(None, state)), same))
        fault = re.fullmatch(r"\.error e => decide \(e = PointerModel\.RavenFault\.(\w+)\) \| \.ok _ => false", result)
        if fault:
            actual.append(f"F:{fault[1]} model")
        else:
            ok = re.fullmatch(r"\.ok r => decide \(r = (?:\(" + LEAN_STATE +
                              r", )?\((\d+) : UInt32\)\)?\) \| \.error _ => false", result)
            require(ok is not None, f"cannot read Lean outcome: {line}")
            *output_state, returned = ok.groups()
            actual.append(("S:{" + ",".join(output_state) + "} " if output_state[0] else "") +
                          f"R:{returned}")
    return rows, actual


def native_build(directory, name, package, fixture_root=None):
    flags = [f"-collection:pointers={fixture_root}"] if fixture_root is not None else []
    binary = directory / name
    run(directory, f"{name}-check", ["odin", "check", package, "-vet", *flags])
    run(directory, f"{name}-build", ["odin", "build", package, "-o:none", f"-out:{binary}", *flags])
    return binary


def validate_native_driver(path, rows):
    text = path.read_text()
    batch = text.split('if os.args[1] == "all" {', 1)[1].split("return", 1)[0]
    safe = {index: row for index, row in enumerate(rows) if row.name in SUCCESS}
    require(safe and [int(v) for v in re.findall(r"v_(\d+)\(\)", batch)] == list(safe),
            "native batch diverges from the safe source call list")
    bodies = re.findall(r"^v_(\d+) :: proc\(\) \{ // (\w+)\n(.*?)^\}", text, re.M | re.S)
    require(len(bodies) == len(safe), "wrong native procedure count")
    for index, name, body in bodies:
        row = safe.pop(int(index))
        require(name == row.name, f"unsafe native row {index}: {name}")
        argv = ["&state"] if row.state else []
        if row.same:
            argv.append("a0")
            require(f"a0 := {row.same}\n" in body, f"wrong native Boolean argument {index}")
        calls = re.findall(r"\bp\.(\w+)\(([^)]*)\)", body)
        require(calls == [(name, ", ".join(argv))], f"unexpected native call in row {index}")
        if row.state:
            digit, left, right, linked = row.state
            expected = f"p.State{{digit = u32({digit}), left = u32({left}), right = u32({right}), linked = {linked}}}"
            require(expected in body, f"wrong native state input {index}")
    require(not safe, "missing native cases")


def compare_vectors(directory, quint, lean):
    inputs, quint_actual = quint_rows(quint)
    lean_inputs, lean_actual = lean_rows(lean)
    require(inputs == lean_inputs, "Quint and Lean vector inputs differ")
    expected_counts = {name: COUNT for name in SUCCESS | FAULTS}
    require({row.name: sum(x.name == row.name for x in inputs) for row in inputs} == expected_counts,
            "wrong procedure coverage")
    for name in ("alias_effect", "alias_checks"):
        require({row.same for row in inputs if row.name == name} == {"true", "false"}, "missing alias branch")
    expected = [f"F:{FAULTS[row.name]} model" if row.name in FAULTS else reference(row) for row in inputs]
    require(quint_actual == lean_actual == expected, "backend outcomes differ from independent values")
    safe, faults, oracle = [], [], []
    for index, row in enumerate(inputs):
        if row.name in FAULTS:
            faults.append(f"{index} {expected[index]}")
            oracle.extend([str(index), row.name, *row.state])
        else:
            safe.append(f"{index} {expected[index]}")
    expected_file = "\n".join(f"{i} {outcome}" for i, outcome in enumerate(expected)) + "\n"
    for backend in ("quint", "lean"):
        require((directory / backend / "vectors.expected").read_text() == expected_file,
                f"{backend}: evaluator IDs or answers differ from expected rows")
    driver = directory / "quint/vectors.odin"
    require(driver.read_bytes() == (directory / "lean/vectors.odin").read_bytes(),
            "the two native drivers differ")
    validate_native_driver(driver, inputs)
    native = native_build(directory, "native", driver.parent, SOURCE)
    _, output = run(directory, "native-results", [native, "all"])
    require(output.splitlines() == safe, f"wrong native results\n{output}")
    checked = native_build(directory, "checked", SOURCE / "oracle")
    _, output = run(directory, "checked-faults", [checked, *oracle])
    expected_checked = [f"{i} F:{FAULTS[row.name]} S:{{{','.join(row.state)}}}"
                        for i, row in enumerate(inputs) if row.name in FAULTS]
    require(output.splitlines() == expected_checked, f"wrong checked fault results\n{output}")
    return len(safe), len(faults)


def quint_batch(directory, vectors_file):
    names = re.findall(r"^  run (vec_\w+) =", vectors_file.read_text(), re.M)
    require(len(names) == len(set(names)) == len(SUCCESS | FAULTS), "wrong Quint vector group count")
    batch = directory / "pointer_vector_batch.qnt"
    batch.write_text('module pointer_vector_batch {\n'
                     '  import pointer_model_vectors.* from "./pointer_vectors"\n'
                     '  run all_vectors = all {\n    ' + ",\n    ".join(names) + "\n  }\n}\n")
    _, result = run(directory, "quint-vectors", ["quint", "test", batch, "--backend", "rust", "--seed", "17", "--max-samples", "1", "--match", "^all_vectors$"])
    require("ok all_vectors passed 1 test(s)" in result, "Quint did not execute the vector batch")


def lean_contract(directory, *, fails=None):
    env = {**os.environ, "LEAN_PATH": str(directory.absolute())}
    run(directory, "compile-lean", ["lean", "-DwarningAsError=true", "-o", "PointerModel.olean", "PointerModel.lean"],
        env=env, cwd=directory)
    run(directory, "audit-lean-model", [LEAN, "audit-file", "defs", "PointerModel.lean"], env=env, cwd=directory)
    proof = directory / "PointerProofs.lean"
    shutil.copyfile(SOURCE / proof.name, proof)
    _, result = run(directory, "prove", [LEAN, "prove", proof.name], codes=(1,) if fails else (0,), env=env, cwd=directory)
    if fails:
        locations = [i for i, line in enumerate(proof.read_text().splitlines(), 1) if line.startswith("theorem ")]
        start = next(i for i in locations if proof.read_text().splitlines()[i - 1].startswith(f"theorem {fails} "))
        end = min((i for i in locations if i > start), default=start + 5)
        errors = [line for line in result.splitlines() if "error:" in line]
        require(errors and all(
            (match := re.search(r"PointerProofs\.lean:(\d+):\d+: error: (.*)", line))
            and start <= int(match[1]) < end and ("rfl" in match[2] or "not definitionally equal" in match[2])
            for line in errors
        ), f"{fails}: unexpected Lean rejection\n{result}")
    return env


WITNESSES = {
    "neverSame": ("same", "", "{ digit: 42, left: 7, right: 8, linked: true }", 7),
    "neverDead": ("dead", "Use_After_Free", None, 0),
    "neverNull": ("null", "Null_Deref", None, 0),
    "aliasEffect": ("same", "", "{ digit: 42, left: 7, right: 8, linked: true }", 8),
    "linkedWrite": ("linked", "", "{ digit: 42, left: 12, right: 9, linked: true }", 9),
}


def veil_fixture(directory, source):
    fixture = directory / "fixture"
    fixture.mkdir(parents=True)
    shutil.copyfile(source, fixture / MODEL_SOURCE)
    extract(directory, fixture, "quint")
    shutil.copyfile(SOURCE / "pointer_spec.qnt", directory / "pointer_spec.qnt")
    return fixture


def veil(directory, invariant):
    expect_violation = invariant != "safe"
    _, result = run(directory, "veil-" + invariant, [RAVEN, "quint", "verify", directory / "pointer_spec.qnt",
                    "--backend", "veil", "--invariant", invariant, "--max-steps", "2", "--verbosity", "2"],
                    codes=(1,) if expect_violation else (0,))
    if not expect_violation:
        require("[Veil] Explored 21 states and 45 transitions, with a diameter of 2." in result
                and "No violation found" in result, f"missing bounded Veil pass\n{result}")
        return
    require("[violation] Found an issue" in result and "found a counterexample" in result,
            f"{invariant}: no Veil counterexample\n{result}")
    states = re.findall(r"\[State \d+\]\s*\{(.*?)\n\}", result, flags=re.S)
    require(len(states) == 2, f"{invariant}: no one-step witness\n{result}")
    op, fault, state, value = WITNESSES[invariant]
    initial = "{ digit: 6, left: 0, right: 0, linked: false }"
    body = states[-1]
    fields = (f'operation: "{op}",', f'fault: "{fault}",', f"returned: {value},", "steps: 1")
    require(all(field in body for field in fields), f"{invariant}: wrong witness\n{result}")
    for label, expected in (("previous", initial), ("current", state or initial)):
        record = re.search(rf"{label}: (\{{[^}}]+\}})", body)
        require(record is not None and dict(re.findall(r"(\w+): (\w+)", record[1])) ==
                dict(re.findall(r"(\w+): (\w+)", expected)),
                f"{invariant}: wrong witness {label} state\n{result}")


def refusals(directory):
    cases = {
        "raw": ("E_RAW_POINTER", "f :: proc(p: rawptr) {}"),
        "raw_convert": ("E_RAW_POINTER", "f :: proc() { p: ^u32; _ = rawptr(p) }"),
        "transmute": ("E_RAW_POINTER", "f :: proc() { p: ^u32; _ = transmute(uintptr)p }"),
        "address_integer": ("E_RAW_POINTER", "f :: proc() { p: ^u32; p = transmute(^u32)uintptr(7) }"),
        "multi": ("E_RAW_POINTER", "f :: proc() { p: [^]u32; _ = p }"),
        "nested": ("E_RAW_POINTER", "f :: proc() { p: ^^u32; _ = p }"),
        "ffi": ("E_FOREIGN", 'foreign import libc "system:c"\nforeign libc { address :: proc() -> rawptr --- }'),
        "arithmetic": (None, "f :: proc() { p: ^u32; _ = p + 1 }"),
        "same_allocation": (None, "f :: proc() { p: ^u32; q := p; _ = p - q }"),
        "cross_allocation": (None, "f :: proc() { p := new(u32); q := new(u32); _ = p - q }"),
        "wrong_type": (None, "f :: proc() { p: ^u32; q: ^u64; p = q }"),
        "interior": ("E_RAW_POINTER", "Box :: struct { x: u32 }\nf :: proc() { p := new(Box); q := &p.x; _ = q; free(p) }"),
        "direct_escape": (None, "f :: proc() -> ^u32 { x: u32; return &x }"),
        "record_escape": (None, "Box :: struct { p: ^u32 }\nf :: proc() -> Box { x: u32; return Box{&x} }"),
        "array_escape": ("E_BORROW_ESCAPE", "Box :: struct { p: ^u32 }\nf :: proc(a: [1]Box) { _ = a }"),
        "state_escape": ("E_BORROW_ESCAPE", "Box :: struct { p: ^u32 }\nState :: struct { a: [1]Box }\nf :: proc(s: ^State) {}"),
        "stack_free": ("E_BORROW_ESCAPE", "f :: proc() { p := new(u32); free(p); x: u32; q: ^u32 = &x; _ = q }"),
        "inner_stack": ("E_BORROW_ESCAPE", "f :: proc(flag: bool) { p: ^u32; if flag { x: u32; p = &x }; _ = p }"),
        "deferred_write": ("E_DEFER", "f :: proc() { p: ^u32; defer p^ = 1; p = new(u32); free(p) }"),
        "deferred_read": ("E_DEFER", "f :: proc() { p: ^u32; x: u32; defer x = p^; p = new(u32); free(p); _ = x }"),
        "reused_address": ("E_BORROW_ESCAPE", "f :: proc() -> bool { a := new(u32); free(a); b := new(u32); defer free(b); return a == b }"),
        "scoped_deferred_reuse": ("E_BORROW_ESCAPE", "f :: proc(flag: bool) -> bool { a := new(u32); "
                                  "if flag { defer free(a) }; b := new(u32); defer free(b); return a == b }"),
        "branch_new": ("E_HEAP_ALLOC", "f :: proc(flag: bool) { p: ^u32; if flag { p = new(u32) }; free(p) }"),
        "guarded_short_circuit": ("E_UNSUPPORTED_SYNTAX", "f :: proc(flag: bool) -> bool { p: ^u32; return flag && p^ == 0 }"),
        "ambiguous_reads": ("E_UNSUPPORTED_SYNTAX", "f :: proc() -> u32 { p: ^u32; q: ^u32; return p^ + q^ }"),
        "recursive": ("E_UNSUPPORTED_SYNTAX", "r :: proc(p: ^u32) { r(p) }\nf :: proc() { p: ^u32; r(p) }"),
        "mixed_callers": ("E_BORROW_ESCAPE", "g :: proc(p: ^u32) { p^ = 1 }\n"
                           "f :: proc() { p: ^u32; g(p) }\nh :: proc() { x: u32; g(&x) }"),
    }

    def chain(n):
        return "\n".join(f"h{i} :: proc(p: ^u32) {{ h{i+1}(p) }}" for i in range(n - 1)) + \
            f"\nh{n-1} :: proc(p: ^u32) {{ _ = p == nil }}\nf :: proc() {{ p: ^u32; h0(p) }}"

    def sites(n):
        return "h :: proc(p: ^u32) { _ = p == nil }\nf :: proc() { p: ^u32; " + "h(p); " * n + "}"

    def targets(n):
        body = "\n".join(f"    p{i} := new(u32); free(p{i})" for i in range(n - 1))
        return "f :: proc() {\n    p: ^u32\n    p = new(u32)\n    free(p)\n" + body + "\n}"

    cases.update(depth=("E_UNSUPPORTED_SYNTAX", chain(5)), sites=("E_UNSUPPORTED_SYNTAX", sites(9)),
                 targets=("E_HEAP_ALLOC", targets(9)))
    scratch = directory / "refusals"
    scratch.mkdir()
    for name, (code, body) in cases.items():
        source = scratch / f"{name}.odin"
        source.write_text(f"package refusal\n{body}\n")
        _, result = run(scratch, name, [IR, "check", ADV, source], codes=(1,))
        if code is None:
            require(re.search(rf"{name}\.odin\(\d+:\d+\) Error:", result) and "error[E_" not in result,
                    f"{name}: expected positioned native refusal\n{result}")
        else:
            require(re.search(rf"{name}\.odin:\d+:\d+: error\[{code}\]", result), f"{name}: wrong refusal\n{result}")
        if name in ("direct_escape", "record_escape"):
            _, ir_result = run(scratch, name + "-ir", [IR, "check", ADV, source], codes=(1,),
                               env={**os.environ, "RAVEN_IR_NO_ODIN_CHECK": "1"})
            require(re.search(rf"{name}\.odin:\d+:\d+: error\[E_BORROW_ESCAPE\]", ir_result),
                    f"{name}: wrong extractor escape refusal\n{ir_result}")
    accepted = {
        "max_depth": chain(4), "max_calls": sites(8), "max_targets": targets(8),
        "shadow": """f :: proc() -> u32 {
    x: u32 = 1
    p: ^u32 = &x
    { p: u32 = 9; x = p }
    return p^
}
""",
        "mutual": """A :: struct { b: ^B }
B :: struct { a: ^A }
f :: proc() -> bool {
    a: A
    b: B
    a.b = &b
    b.a = &a
    return a.b.a == &a
}
""",
        "nullable_call": "g :: proc(p: ^u32) -> bool { return p == nil }\nf :: proc() -> bool { return g(nil) }",
        "legacy_nil_container": "f :: proc() { a := make([]u32, 0); delete(a); p: ^u32 = nil; free(p); free(nil) }",
    }
    for name, body in accepted.items():
        source = scratch / f"{name}.odin"
        source.write_text(f"package admission\n{body}\n")
        run(scratch, name, [IR, "check", ADV, source])
    _, core = run(scratch, "core-pointer", [IR, "check", "--fragment=core", FIXTURE], codes=(1,))
    require("error[E_POINTER_FIELD]" in core and "error[E_RAW_POINTER]" in core, "changed core pointer refusals")


def odin_units(directory):
    flags = [ATTR, "-collection:raven=tests/parity_native", "-collection:advc=tests/adv_corpus",
             "-collection:memory=tests/ir_memory", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
    run(directory, "units-check", ["odin", "check", "ir/adv_tests", "-no-entry-point", *flags])
    binary = directory / "pointer-units"
    names = ("pointer_faults_preserve_caller", "pointer_refusal_is_atomic", "test_borrow_statement_rules_with_exact_positions")
    run(directory, "units-run", ["odin", "test", "ir/adv_tests", "-keep-executable", "-o:none",
                                 f"-out:{binary}", *flags, "--", "-tests:" + ",".join(names)])


def mutant_source(directory, old, replacement):
    directory.mkdir()
    source = directory / MODEL_SOURCE
    original = (FIXTURE / MODEL_SOURCE).read_text()
    require(original.count(old) == 1, f"expected exactly one mutation anchor {old!r}")
    source.write_text(original.replace(old, replacement, 1))
    return source


def mutant(directory, old, replacement, procedure, invariant, baseline_rows):
    source = mutant_source(directory, old, replacement)
    fixture = veil_fixture(directory / "model", source)
    extract(directory, fixture, "lean")
    lean_contract(directory, fails=procedure)
    output = vectors(directory, fixture, "quint", "pointer_model")
    rows, results = quint_rows(output)
    require(rows == [row for row in baseline_rows if row.name in {"alias_effect", "linked_write",
                                                                 "dead_alias", "null_link", "double_free"}],
            "mutant vector inputs differ from the clean extraction")
    expected = [f"F:{FAULTS[row.name]} model" if row.name in FAULTS else reference(row) for row in rows]
    for index, row in enumerate(rows):
        if row.name == procedure:
            if procedure == "linked_write":
                expected[index] = "S:{42,12,9,true} R:9"
            elif row.same == "true":
                expected[index] = "S:{42,7,8,true} R:8"
    require(results == expected, f"{procedure}: unexpected evaluator mutation result {results}")
    driver = directory / "quint/vectors.odin"
    validate_native_driver(driver, rows)
    binary = native_build(directory, "native-mutant", driver.parent, fixture.parent)
    _, native = run(directory, "mutant-native", [binary, "all"])
    require(native.splitlines() == [f"{i} {expected[i]}" for i, row in enumerate(rows) if row.name in SUCCESS],
            f"{procedure}: wrong native mutation result\n{native}")
    veil(directory / "model", invariant)


def main():
    if sys.version_info[:2] != (3, 13):
        require("--pinned" not in sys.argv, "mise did not select Python 3.13")
        os.execvp("mise", ["mise", "exec", "--", "python3", "-B", __file__, "--pinned"])
    started = time.monotonic()
    directory = Path(tempfile.mkdtemp(prefix="ir-pointers-", dir=ROOT / ".raven")).resolve(strict=True)
    print(f"pointer verification logs: {directory}", flush=True)
    _, distribution = run(directory, "lean-toolchain", ["mise", "where", "github:leanprover/lean4"])
    pin_lean_path(os.environ, distribution, ROOT)
    run(directory, "existing-quint", [IR, "check-quint", "examples/bounded_layout", "specs/extracted/bounded_layout.qnt"])
    run(directory, "existing-lean", [IR, "check-lean", "ir/kernel", "--module", "IrKernel", "proofs/self/IrKernelExtracted.lean"])
    run(directory, "ir-check", [IR, "check", ADV, FIXTURE])
    run(directory, "dump", [IR, "dump", ADV, FIXTURE])
    _, obligations = run(directory, "obligations", [IR, "obligations", ADV, FIXTURE])
    for kind in ("Allocator_Succeeds", "Within_Capacity", "Non_Null", "Index_In_Bounds",
                 "Live_Access", "Live_Release", "No_Leak"):
        require(f": {kind} " in obligations, f"missing {kind} obligation")
    require(obligations.count("Allocator_Succeeds double_free_field (") == 3, "wrong logical release obligation count")
    model = directory / "model"
    veil_fixture(model, FIXTURE / MODEL_SOURCE)

    def quint_checks():
        output = vectors(directory, FIXTURE, "quint", extract(directory, FIXTURE, "quint"))
        quint_batch(directory, output)
        return output

    def lean_checks():
        output = vectors(directory, FIXTURE, "lean", extract(directory, FIXTURE, "lean"))
        env = lean_contract(directory)
        run(directory, "lean-vectors", ["lean", "-DwarningAsError=true", output.name], env=env, cwd=directory)
        return output

    with ThreadPoolExecutor(max_workers=3) as workers:
        quint_future = workers.submit(quint_checks)
        lean_future = workers.submit(lean_checks)
        safe = workers.submit(veil, model, "safe")
        accepted = workers.submit(refusals, directory)
        units = workers.submit(odin_units, directory)
        quint_output = quint_future.result()
        native = workers.submit(compare_vectors, directory, quint_output, lean_future.result())
        witnesses = [workers.submit(veil, model, name) for name in ("neverSame", "neverDead", "neverNull")]
        accepted.result()
        units.result()
        native_count, fault_count = native.result()
        safe.result()

        baseline_rows, _ = quint_rows(quint_output)
        mutants = [
            workers.submit(mutant, directory / "alias-mutant",
                           "result := pair(first, second)", "result := pair(first, &b); _ = second",
                           "alias_effect", "aliasEffect", baseline_rows),
            workers.submit(mutant, directory / "link-mutant", "copy.next.val^ = 12", "a.val^ = 12; _ = copy",
                           "linked_write", "linkedWrite", baseline_rows),
        ]
        for future in witnesses + mutants:
            future.result()
    elapsed = time.monotonic() - started
    require(elapsed < 120, f"pointer verification took {elapsed:.2f}s (budget 120s)")
    print(f"pointer verification passed in {elapsed:.2f}s: {native_count} native calls, "
          f"{fault_count} checked faults, {native_count + fault_count} vectors per backend, "
          "5 audited theorems, 21 Veil states, 45 transitions, 3 witnesses and 2 source mutants")


if __name__ == "__main__":
    main()
