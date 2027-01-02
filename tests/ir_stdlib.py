"""Exercise the curated call boundary and compare executable extractions with Odin."""

from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
from time import monotonic

from ir_imports import ADV, ATTR, OTHER_OS, ROOT, compiler_workspace, ir, quint_test, run, write

FIXTURES = ROOT / "tests/ir_stdlib"
MODEL = "stdlib_model"
NAMESPACE = "StdlibModel"
DIV_ANCHOR = "divisor: u8 = 3\nreturn m.floor_div(x, divisor)"
REM_ANCHOR = "divisor: u8 = 3 // remainder control"
CALL_COUNT = 12  # eight vectors plus four small-biased advanced vectors


def odin_string(data):
    return '"' + "".join(chr(b) if 32 <= b < 127 and b not in (34, 92) else f"\\x{b:02x}" for b in data) + '"'


def fixture(work):
    expected = {}
    public = set()
    app = ['''package app
import m "base:intrinsics"
import mem "core:mem"
import local_math "../math"

Box :: struct { value: u8 }
@(private)
shadow :: proc() -> u8 {
    m := Box{value = 16}
    m.value = 17
    return m.value
}
''']

    target = app

    def proc(name, t, body, params="", result=None, checked=False):
        if checked:
            target.append("@(raven_checked)\n")
        target.append(f"{name} :: proc({params}) -> {t} {{\n{body}\n}}\n")
        public.add(name)
        if result is not None:
            expected[name] = str(result).lower()

    def rounded(value, align, signed):
        value = (-(-value // align) * align) % (1 << 64)
        return value - (1 << 64) if signed and value >= 1 << 63 else value

    proc("round_uint", "uint", "return mem.align_forward_uint((x), 8)", "x: uint", checked=True)
    proc("round_int", "int", "return mem.align_forward_int(x, 8)", "x: int", checked=True)
    for name, kind, x, a, expression in (
        ("align_zero", "uint", 0, 8, "round_uint(x)"),
        ("align_exact", "uint", 8, 8, "round_uint(x)"),
        ("align_next", "uint", 9, 8, "round_uint(x)"),
        ("align_uint_max", "uint", (1 << 64) - 1, 8, "round_uint(x)"),
        ("align_negative", "int", -9, 8, "round_int(x)"),
        ("align_int_max", "int", (1 << 63) - 1, 8, "round_int(x)"),
        ("align_unit", "uint", (1 << 64) - 1, 1, "mem.align_forward_uint(x, 1)"),
        ("align_large", "uint", 4097, 4096, "mem.align_forward_uint(x, 4_096)"),
        ("runtime_uint", "uint", (1 << 64) - 1, 8, "local_math.round_unsigned(x)"),
        ("runtime_int", "int", (1 << 63) - 1, 8, "local_math.round_signed(x)"),
    ):
        proc(name, kind, f"x: {kind} = {x}\nreturn {expression}", result=rounded(x, a, kind == "int"))
    proc("shadow_value", "u8", "return shadow()", result=17)
    division = ['package app\nimport m "core:math"\n']
    other_names = public.copy()
    target = division
    for width in (8, 16, 32):
        t = f"u{width}"
        tag = "" if width == 8 else str(width)
        for opname, member in (("quotient", "floor_div"), ("remainder", "floor_mod")):
            control = " // remainder control" if width == 8 and opname == "remainder" else ""
            proc(opname + tag, t, f"divisor: {t} = 3{control}\nreturn m.{member}(x, divisor)", f"x: {t}")
        largest = (1 << width) - 1
        for i, (x, y) in enumerate(((0, 1), (7, 3), (largest, 2), (largest, largest), (8, 3))):
            if i == 4 and width != 8:
                continue
            q, r = divmod(x, y)
            for operation, member, result in (("quotient", "floor_div", q), ("remainder", "floor_mod", r)):
                if i in (1, 4):
                    expression = f"{operation}{tag}(x)"
                    body = f"x: {t} = {x}\nreturn {expression}"
                else:
                    body = f"x: {t} = {x}\ny: {t} = {y}\nreturn m.{member}(x, y)"
                proc(f"{operation}_u{width}_{i}", t, body, result=result)

    division_names = public - other_names
    target = app
    proc("pop", "u8", "return m.count_ones(x)", "x: u8")
    proc("swapped", "u16", "return m.byte_swap(x)", "x: u16")
    for x in (0, 1, 0x81, 0x55, 255):
        proc(f"pop_{x}", "u8", f"return pop({x})", result=x.bit_count())
    for x in (0, 0x1234, 0x8000, 65535):
        proc(f"swap_{x}", "u16", f"return swapped({x})", result=int.from_bytes(x.to_bytes(2, "big"), "little"))

    def array(name, values):
        return f"{name} := [{len(values)}]u8{{{', '.join(map(str, values))}}}\n"

    slices = ['package app\nimport s "core:slice"\n']
    target = slices
    a = bytes(range(4))
    for i, (values, needle) in enumerate(((a, 0), (a, 3), (a, 4), (b"\x01\x02\x01", 1))):
        proc(f"contains_{i}", "bool", array("a", values) + f"needle: u8 = {needle}\nreturn s.contains(a[:], needle)",
             result=needle in values)
    full = bytes(range(16))
    for i, (left, right) in enumerate(((a, a), (a, a[:-1]), (full, full[:-1] + b"\xff"))):
        proc(f"equal_{i}", "bool", array("a", left) + array("b", right) + "return s.equal(a[:], b[:])",
             result=left == right)

    text = ['package app\nimport text "core:strings"\nimport "core:unicode/utf8"\n']
    long_text = ['package app\nimport text "core:strings"\n']
    target = text
    for i, (value, affix) in enumerate((
        (b"", b""), (b"a", b"aa"), (b"abc", b"abc"), (b"a\0z", b"\0z"),
        ("é—é".encode(), "é".encode()), (b"x" * 32, b"x" * 32), (b"cab", b"ca"), (b"xyz", b"qq"),
    )):
        target = long_text if len(affix) == 32 else text
        for label, predicate in (("prefix", bytes.startswith), ("suffix", bytes.endswith)):
            proc(f"{label}_{i}", "bool",
                 f"x := {odin_string(value)}\nreturn text.has_{label}(x, {odin_string(affix)})",
                 result=predicate(value, affix), checked=True)

    target = text
    for i, value in enumerate(("", "ascii", "e\u0301", "\U0001f642")):
        proc(f"runes_{i}", "int", f"return utf8.rune_count_in_string({odin_string(value.encode())})",
             result=len(value.encode().decode("utf-8")))

    for filename, content in (
        ("main", app), ("division", division), ("slices", slices), ("text", text), ("full_affix", long_text),
    ):
        write(work / f"app/{filename}.odin", "\n".join(content))
    public.add("local_alias")
    expected["local_alias"] = "1"
    write(work / "app/alias.odin", '''package app
import m "base:intrinsics"
local_alias :: proc() -> u8 {
    value: u8 = 128
    return m.count_ones(value)
}
''')
    write(work / "app/excluded.odin", f'#+build {OTHER_OS}\npackage app\nimport "core:os"\n')
    write(work / "math/main.odin", '''package runtime_helpers
import rt "base:runtime"
round_signed :: proc(x: int) -> int { return rt.align_forward_int(x, 8) }
round_unsigned :: proc(x: uint) -> uint { return rt.align_forward_uint(x, 8) }
''')
    return public, expected, division_names


def extract(logs, work, model=MODEL, namespace=NAMESPACE):
    for backend, module, file in (("quint", model, f"{model}.qnt"), ("lean", namespace, f"{namespace}.lean")):
        ir(logs, work, f"extract-{backend}", "--module", module, "-o", file)
        ir(logs, work, f"check-{backend}", "--module", module, file, compiler=True)


def vectors(logs, work, public, count=8):
    for backend, module, file, native in (
        ("quint", MODEL, "quint_vectors.qnt", "q"),
        ("lean", NAMESPACE, "Vectors.lean", "l"),
    ):
        (work / native).mkdir()
        extra = ["--import", NAMESPACE] if backend == "lean" else []
        ir(logs, work, f"{backend}-vectors", "--module", module, *extra, "--seed", "7",
           "--count", str(count), "--native", f"{native}/driver", "--native-import", "../app", "-o", file)
    expected = (work / "q/driver.expected").read_bytes()
    assert expected and expected == (work / "l/driver.expected").read_bytes()
    source = (work / "q/driver.odin").read_text()
    assert source == (work / "l/driver.odin").read_text()
    assert 'import p "../app"' in source
    assert not re.search(r'^import \w+ "(?:core:math|core:mem|base:runtime|core:slice|core:strings|base:intrinsics)', source, re.M)
    procedures = re.findall(r"v_(\d+) :: proc\(\) \{ // (\w+)", source)
    per_call = count + count // 2
    assert Counter(name for _, name in procedures) == {name: per_call for name in public}
    rows = {}
    for i, ((index, name), row) in enumerate(zip(procedures, expected.decode().splitlines(), strict=True)):
        assert int(index) == i and row.startswith(f"{i} R:"), (i, row)
        rows.setdefault(name, []).append(row.split(" R:", 1)[1])
    return rows


def native(logs, work, expected):
    run(logs, work, "odin", "check", "q", ATTR, "-vet")
    run(logs, work, "odin", "build", "q", ATTR, "-o:none", "-out:q/replay")
    actual, _ = run(logs, work, work / "q/replay", "all")
    assert actual == expected and actual


def lean_model(logs, work, lean, namespace):
    env = {
        "LEAN_PATH": str(work),
        "PATH": os.pathsep.join((str(lean.parent), os.environ["PATH"])),
        "RAVEN_LEAN_SRC": str(work),
        "RAVEN_LEAN_OLEAN": str(work / "olean"),
    }
    run(logs, work, lean, "-DwarningAsError=true", "-o", f"{namespace}.olean", f"{namespace}.lean", env=env)
    return env


def lean_proof(logs, work, env, proof, failure=None):
    shutil.copyfile(FIXTURES / proof, work / proof)
    out, err = run(logs, ROOT, ROOT / "bin/raven-lean", "prove", work / proof, env=env, status=int(failure is not None))
    report = (out + err).decode()
    assert "definition audit ok" in report, report
    if failure is None:
        assert "axiom audit ok" in report, report
        return
    lines = (work / proof).read_text().splitlines()
    start = next(i for i, line in enumerate(lines, 1) if line.startswith(f"theorem {failure} "))
    end = next((i for i, line in enumerate(lines, 1) if i > start and line.startswith("theorem ")), len(lines) + 1)
    errors = [line for line in report.splitlines() if "error:" in line]
    assert len(errors) == 1, report
    issue = re.search(rf"{re.escape(proof)}:(\d+):\d+: error: .*change.*failed", errors[0])
    assert issue and start <= int(issue[1]) < end and "definitionally equal" in report, report


def vector_groups(work, filename):
    source = (work / filename).read_text()
    groups = re.findall(r"(?ms)^  run (vec_\w+_\d+) = \{ assert\(\n(.*?)^  \) \}", source)
    assert groups and len(groups) == len(dict(groups)), filename
    return dict(groups)


def quint_vectors(logs, work, public, model="quint_vectors", reference=None):
    file = f"{model}.qnt"
    groups = vector_groups(work, file)
    names = {name.removeprefix("vec_").rsplit("_", 1)[0] for name in groups}
    if public is not None:
        assert names == public, (names, public)
    if reference is not None:
        assert groups.keys() <= reference.keys() and all(reference[name] == body for name, body in groups.items())
    module = f"{MODEL}_vectors" if model == "quint_vectors" else model
    output = quint_test(logs, work, file, module, "vec_.*")
    assert set(re.findall(r"\b(vec_\w+_\d+) passed\b", output)) == groups.keys(), output
    return groups


def quint_part(logs, clean, root, names, reference):
    # Typecheck independent source partitions to avoid a large Quint module's
    # inference cost. Each partition executes the identical generated vector bodies.
    work = root / names[0]
    for name in names:
        file = clean / f"app/{name}.odin"
        write(work / "app" / file.name, file.read_text())
    if "main" in names:
        write(work / "math/main.odin", (clean / "math/main.odin").read_text())
    ir(logs, work, "extract-quint", "--module", MODEL, "-o", f"{MODEL}.qnt")
    ir(logs, work, "quint-vectors", "--module", MODEL, "--seed", "7", "--count", "8", "-o", "quint_vectors.qnt")
    return quint_vectors(logs, work, None, reference=reference)


def veil(logs, work, status):
    binary = ROOT / "bin/raven-quint"
    out, err = run(logs, ROOT, binary, "verify", work / "DivisionSpec.qnt", "--main", "division_spec",
                   "--invariant", "divisionLaw", status=status)
    report = (out + err).decode()
    if status:
        assert "violated divisionLaw: veil" in report and "stepped = true" in report, report
    else:
        assert "holds divisionLaw: veil, 3 states" in report, report
        out, err = run(logs, work, "quint", "run", "DivisionSpec.qnt", "--main", "division_spec",
                       "--invariant", "neverStepped", "--max-samples", "4", "--max-steps", "2",
                       "--seed", "7", "--backend", "rust", "--verbosity", "1", status=1)
        assert b"Invariant violated" in out + err, out + err


def division_contracts(logs, work, failure=None):
    shutil.copyfile(FIXTURES / "DivisionSpec.qnt", work / "DivisionSpec.qnt")
    run(logs, work, "quint", "typecheck", "DivisionSpec.qnt")
    if failure is None:
        output = quint_test(logs, work, "DivisionSpec.qnt", "division_spec", ".*ThreeTest")
        assert "quotientThreeTest passed" in output and "remainderThreeTest passed" in output, output
    else:
        output = quint_test(logs, work, "DivisionSpec.qnt", "division_spec", f"^{failure}ThreeTest$", status=1)
        assert f"{failure}ThreeTest failed" in output and "QNT508" in output, output
    veil(logs, work, int(failure is not None))


def baseline(logs, work):
    public, expected, division_names = fixture(work)
    compiler_workspace(work)
    ir(logs, work, "check", compiler=True)
    ir(logs, work, "check", source=write(work / "single.odin", '''package app
import "core:mem"
round :: proc(x: uint) -> uint { return mem.align_forward_uint(x, 8) }
''').name, compiler=True)
    same_name = work / "same-name"
    write(same_name / "app/main.odin", '''package app
import "core:mem"
import "../math"
f :: proc(x: uint) -> uint {
    return mem.align_forward_uint(x, 8) + math.one()
}
''')
    write(same_name / "math/main.odin", "package math\none :: proc() -> uint { return 1 }\n")
    compiler_workspace(same_name)
    ir(logs, same_name, "check", compiler=True)
    dump, _ = ir(logs, work, "dump")
    mod = json.loads(dump)
    assert mod["word_bits"] == 64
    assert {item["name"] for item in mod["files"]} == {
        "alias.odin", "division.odin", "main.odin", "slices.odin", "text.odin", "full_affix.odin", "../math/main.odin",
    }
    assert {p["name"] for p in mod["procs"] if p["name"].startswith("RvnDep")} == {
        "RvnDep1_round_signed", "RvnDep1_round_unsigned",
    }
    assert b"Bit_And_Not" in dump and b"Div_By_Zero" in dump and b"core:mem" not in dump
    obligations, _ = ir(logs, work, "obligations", compiler=True)
    assert b"Div_Nonzero" in obligations and b"quotient" in obligations and b"remainder" in obligations
    extract(logs, work)
    rows = vectors(logs, work, public)
    for name, value in expected.items():
        assert rows[name] == [value] * CALL_COUNT, (name, value, rows[name])

    return public, expected, division_names


def lean_vectors(logs, work, lean, public):
    env = lean_model(logs, work, lean, NAMESPACE)
    vector_text = (work / "Vectors.lean").read_text()
    assert sum(line.startswith("#guard ") for line in vector_text.splitlines()) == len(public) * CALL_COUNT
    run(logs, work, lean, "-DwarningAsError=true", "Vectors.lean", env=env)


def contract_baseline(logs, clean, work, lean):
    write(work / "app/division.odin", (clean / "app/division.odin").read_text())
    compiler_workspace(work)
    ir(logs, work, "check", compiler=True)
    extract(logs, work)

    env = lean_model(logs, work, lean, NAMESPACE)
    lean_proof(logs, work, env, "DivisionProofs.lean")
    division_contracts(logs, work)


def mutants(pool, logs, root, clean, lean, public, expected):
    controls = (
        ("quotient", DIV_ANCHOR, DIV_ANCHOR.replace("floor_div", "floor_mod"), "quotient_u8_1", "1"),
        ("remainder", REM_ANCHOR, REM_ANCHOR.replace("= 3", "= 2"), "remainder_u8_4", "0"),
    )

    def check(control):
        operation, anchor, replacement, row, value = control
        work = root / operation
        shutil.copytree(clean / "app", work / "app")
        compiler_workspace(work)
        source = work / "app/division.odin"
        original = source.read_text()
        assert original.count(anchor) == 1
        write(source, original.replace(anchor, replacement))
        for backend, module, file in (("quint", MODEL, f"{MODEL}.qnt"), ("lean", NAMESPACE, f"{NAMESPACE}.lean")):
            shutil.copyfile(clean / file, work / file)
            out, err = ir(logs, work, f"check-{backend}", "--module", module, file, status=1, compiler=True)
            assert b"stale" in out + err and b"division.odin" in out + err
        extract(logs, work)
        rows = vectors(logs, work, public, count=1)
        assert rows[row] == [value] and value != expected[row]


        native(logs, work, (work / "q/driver.expected").read_bytes())
        env = lean_model(logs, work, lean, NAMESPACE)
        lean_proof(logs, work, env, "DivisionProofs.lean", failure=f"{operation}_three")
        division_contracts(logs, work, operation)
        print(f"{operation} control changed {row} from {expected[row]} to {value} and failed all three contracts.", flush=True)

    list(pool.map(check, controls))

def faults(logs, work, lean):
    source = '''package app
import m "core:math"
State :: struct { n: u8 }
fault_div :: proc() -> u8 {
    x: u8 = 7
    zero: u8 = 0
    return m.floor_div(x, zero)
}
fault_rem :: proc() -> u8 {
    x: u8 = 7
    zero: u8 = 0
    return m.floor_mod(x, zero)
}
skipped_fault :: proc() -> bool {
    x: u8 = 7
    zero: u8 = 0
    return false && m.floor_div(x, zero) == 0
}
fault_update :: proc(s: ^State) {
    s.n = 99
    x: u8 = 7
    zero: u8 = 0
    s.n = m.floor_mod(x, zero)
}
'''
    write(work / "app/main.odin", source)
    compiler_workspace(work)
    ir(logs, work, "check", compiler=True)
    obligations, _ = ir(logs, work, "obligations", compiler=True)
    for name, line in (("fault_div", 7), ("fault_rem", 12), ("skipped_fault", 17), ("fault_update", 23)):
        assert any(name.encode() in row and b"Div_Nonzero" in row and f":{line}:".encode() in row
                   for row in obligations.splitlines()), obligations
    extract(logs, work, "stdlib_fault", "StdlibFault")
    ir(logs, work, "quint-vectors", "--module", "stdlib_fault", "--seed", "7", "--count", "8",
       "-o", "stdlib_fault_vectors.qnt")
    vectors_text = (work / "stdlib_fault_vectors.qnt").read_text()
    for name in ("fault_div", "fault_rem", "fault_update"):
        assert len(re.findall(rf'{name}(?:\([^\n]*\))?\.fault == "Div_By_Zero"', vectors_text)) == CALL_COUNT
    assert vectors_text.count('skipped_fault == { ret: false, fault: "" }') == CALL_COUNT
    quint_vectors(logs, work, {"fault_div", "fault_rem", "skipped_fault", "fault_update"}, model="stdlib_fault_vectors")
    shutil.copyfile(FIXTURES / "FaultSpec.qnt", work / "FaultSpec.qnt")
    output = quint_test(logs, work, "FaultSpec.qnt", "fault_spec", ".*Test")
    for name in ("zeroDivisor", "zeroRemainder", "shortCircuit", "rollback"):
        assert f"{name}Test passed" in output, output
    env = lean_model(logs, work, lean, "StdlibFault")
    lean_proof(logs, work, env, "FaultProofs.lean")


def refusals(logs, root):
    cases = []

    def add(name, lines, code, line, needle, fragment=ADV, direct=False, extras=None):
        cases.append((name, "package app\n" + lines + "\n", code, line, needle, fragment, direct, extras))

    align = 'import m "core:mem"\nround :: proc(x: uint) -> uint { return m.align_forward_uint(x, 8) }'
    add("core", align, "E_IMPORT", 2, "core:mem", "--fragment=core", direct=True)
    add("unused", 'import "core:mem"', "E_IMPORT", 2, "core:mem")
    for i, (path, member) in enumerate((
        ("core:mem", "copy"), ("base:runtime", "align_backward"), ("core:math", "abs"),
        ("base:intrinsics", "atomic_load"), ("core:slice", "reverse"),
        ("core:strings", "index_byte"), ("core:unicode/utf8", "decode_rune_in_string"),
        ("core:mem", "slice_to_bytes"), ("core:mem", "zero"), ("core:mem", "compare"),
        ("core:slice", "fill"),
    )):
        add(f"unknown-{i}", f'import a "{path}"\nf :: proc(x: u8) -> u8 {{ return a.{member}(x) }}',
            "E_UNKNOWN_CALL", 3, f"{path}.{member}")
    for path in ("core:os", "core:sys/posix", "core:c", "core:fmt", "core:encoding/json",
                 "core:crypto/sha256", "core:crypto/sha2", "core:mem/", "core:mem_extra", "core:./mem"):
        add("path-" + path.replace(":", "-").replace("/", "-"), f'import "{path}"', "E_IMPORT", 2, path)
    add("raw-import", 'import `core:mem`', "E_IMPORT", 2, "core:mem")
    add("blank", 'import _ "core:mem"', "E_IMPORT", 2, "core:mem")
    add("using", 'using import "core:mem"', "E_IMPORT", 2, "core:mem")
    add("attributed", '@(private)\nimport "core:mem"', "E_IMPORT", 3, "core:mem")
    add("capture", 'import "core:mem"\nAlias :: mem.Allocator', "E_IMPORT", 3, "Allocator")
    add("value", 'import "core:mem"\nValue :: mem.align_forward_uint', "E_IMPORT", 3, "align_forward_uint")
    add("discard", 'import "core:mem"\nf :: proc(x: uint) { mem.align_forward_uint(x, 8) }',
        "E_IMPORT", 3, "align_forward_uint")
    add("mixed", align + "\nf :: proc(x: uint) -> uint { return m.copy(x, x) }",
        "E_UNKNOWN_CALL", 4, "core:mem.copy")
    add("generic", align + "\nf :: proc(x: $T) -> T { return m.copy(x, x) }",
        "E_IMPORT", 4, "core:mem.copy")
    add("inactive", align + "\nwhen false { f :: proc(x: uint) -> uint { return m.copy(x, x) } }",
        "E_IMPORT", 4, "core:mem.copy")
    add("nested", 'when false { import "core:os" }', "E_IMPORT", 2, "core:os")
    for i, lines in enumerate((
        'import spec "core:mem"\nimport "raven:spec"',
        'import "raven:spec"\nimport spec "core:mem"',
        'import m "core:mem"\nimport m "base:runtime"',
    )):
        for direct in (False, True):
            add(f"duplicate-{i}-{direct}", lines, "E_IMPORT", 3, "duplicate", direct=direct)
    add("alias-leak", align, "E_UNKNOWN_IDENT", 2, "m",
        extras={"app/use.odin": "package app\nf :: proc() -> uint { return m.align_forward_uint }\n"})
    add("foreign", 'foreign import foo "system:libc"', "E_FOREIGN", 2, "foreign")
    add("rawptr", 'f :: proc(x: rawptr) {}', "E_RAW_POINTER", 2, "raw pointers")
    add("transmute", 'f :: proc(x: u8) -> i8 { return transmute(i8)x }', "E_UNSUPPORTED_SYNTAX", 2, "transmute")
    for i, operand in enumerate(("0", "3", "8192", "a", "0x8")):
        add(f"alignment-{i}", f'import "core:mem"\nf :: proc(x, a: uint) -> uint {{ return mem.align_forward_uint(x, {operand}) }}',
            "E_UNKNOWN_CALL", 3, "core:mem.align_forward_uint")
    add("alignment-i64", 'import "core:mem"\nf :: proc(x: i64) -> i64 { return mem.align_forward_int(x, 8) }',
        "E_UNKNOWN_CALL", 3, "core:mem.align_forward_int")
    add("named", 'import "core:math"\nf :: proc(x: u8) -> u8 { return math.floor_div(x = x, y = x) }',
        "E_UNKNOWN_CALL", 3, "core:math.floor_div")
    add("nested-call", 'import "core:math"\nf :: proc(x: u8) -> u8 { return math.floor_div(u8(x), x) }',
        "E_UNKNOWN_CALL", 3, "core:math.floor_div")
    add("literal-operand", 'import "base:intrinsics"\nf :: proc() -> u8 { return intrinsics.count_ones(1) }',
        "E_UNKNOWN_CALL", 3, "base:intrinsics.count_ones")
    add("wide-bits", 'import "base:intrinsics"\nf :: proc(x: u32) -> u32 { return intrinsics.count_ones(x) }',
        "E_UNKNOWN_CALL", 3, "base:intrinsics.count_ones")
    add("float", 'import "core:math"\nf :: proc(x: f32) -> f32 { return math.floor_div(x, x) }',
        "E_FLOAT", 3, "f32")
    add("signed", 'import "core:math"\nf :: proc(x: i32) -> i32 { return math.floor_div(x, x) }',
        "E_UNKNOWN_CALL", 3, "core:math.floor_div")
    add("distinct", 'import "core:math"\nW :: distinct u8\nf :: proc(x: W) -> W { return math.floor_div(x, x) }',
        "E_UNKNOWN_CALL", 4, "core:math.floor_div")
    add("partial", 'import "core:slice"\nf :: proc(x: u8) -> bool { a := [2]u8{}; return slice.contains(a[0:1], x) }',
        "E_UNKNOWN_CALL", 3, "core:slice.contains")
    add("array-parameter", 'import "core:slice"\nf :: proc(a: [2]u8, x: u8) -> bool { return slice.contains(a[:], x) }',
        "E_UNKNOWN_CALL", 3, "core:slice.contains")
    add("live-borrow", '''import "core:slice"
f :: proc(x: u8) -> bool {
    a := [2]u8{1, 2}
    b := [1]u8{1}
    p := &a[0]
    same := slice.equal(a[:], b[:])
    p^ = x
    return same
}''', "E_BORROW_CONFLICT", 7, "borrowed by 'p'")
    add("utf8", 'import "core:unicode/utf8"\nf :: proc() -> int { return utf8.rune_count_in_string("\\xff") }',
        "E_STRING", 3, "core:unicode/utf8.rune_count_in_string")
    add("long-affix", f'import "core:strings"\nf :: proc() -> bool {{ x := ""; return strings.has_prefix(x, "{"a" * 33}") }}',
        "E_STRING", 3, "exceeds 32")
    add("long-string", f'import "core:strings"\nf :: proc() -> bool {{ x := "{"a" * 33}"; return strings.has_suffix(x, "") }}',
        "E_STRING", 3, "exceeds 32")
    add("dynamic-utf8", 'import "core:unicode/utf8"\nf :: proc() -> int { x := ""; return utf8.rune_count_in_string(x) }',
        "E_UNKNOWN_CALL", 3, "core:unicode/utf8.rune_count_in_string")

    def check(case):
        name, source, code, line, offender, fragment, direct, extras = case
        work = root / name
        file = "main.odin" if direct else "app/main.odin"
        write(work / file, source)
        for path, text in (extras or {}).items():
            write(work / path, text)
        operand = file if direct else "app"
        for command in ("check", "extract-quint", "extract-lean", "quint-vectors", "lean-vectors"):
            output = [] if command == "check" else ["-o", f"{command}.out"]
            _, err = ir(logs, work, command, *output, source=operand, fragment=fragment, status=1)
            if output:
                assert not (work / output[1]).exists(), (name, command)
            filename = "use.odin" if extras else "main.odin"
            assert re.search(rf"{re.escape(filename)}:{line}:\d+: error\[{code}\]", err.decode()), (name, err)
            assert offender.encode() in err, (name, err)

    for case in cases:
        check(case)
    print(f"{len(cases)} refusal cases blocked check, extraction and vector generation.", flush=True)


def allocation(logs):
    run(logs, ROOT, "odin", "check", "tests/ir_allocation", ATTR, "-vet", "-no-entry-point")
    run(logs, ROOT, ROOT / "bin/raven", "builds", "odin", "test", "tests/ir_allocation", ATTR,
        "-vet", "-o:none", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
        "--", "-tests:ir_refused_stdlib_allocations_reject_the_module,ir_stdlib_fault_preserves_caller")


def main():
    started = monotonic()
    root = Path(tempfile.mkdtemp(prefix="ir-stdlib-", dir=ROOT / ".raven")).resolve()
    logs = root / "logs"
    logs.mkdir()
    print(f"IR standard library evidence: {logs}", flush=True)
    lean_out, _ = run(logs, ROOT, "mise", "which", "lean")
    lean = Path(lean_out.decode().strip())
    clean = root / "clean"
    public, expected, division_names = baseline(logs, clean)
    contract = root / "contract"
    reference = vector_groups(clean, "quint_vectors.qnt")
    assert {name.removeprefix("vec_").rsplit("_", 1)[0] for name in reference} == public
    with ThreadPoolExecutor(max_workers=3) as pool:
        lean_check = pool.submit(lean_vectors, logs, clean, lean, public)
        native_check = pool.submit(native, logs, clean, (clean / "q/driver.expected").read_bytes())
        quint_checks = [
            pool.submit(quint_part, logs, clean, root / "quint-parts", names, reference)
            for names in (("slices",), ("full_affix",), ("text",), ("main", "alias"), ("division",))
        ]
        contract_check = pool.submit(contract_baseline, logs, clean, contract, lean)
        extra = [
            pool.submit(faults, logs, root / "faults", lean),
            pool.submit(refusals, logs, root / "rejected"),
            pool.submit(allocation, logs),
        ]
        seen = set()
        for check in quint_checks:
            groups = check.result()
            assert seen.isdisjoint(groups)
            seen.update(groups)
        assert seen == reference.keys()
        lean_check.result()
        native_check.result()
        print(f"Four-way baseline passed for {len(public)} wrappers and {len(public) * CALL_COUNT} rows.", flush=True)
        contract_check.result()
        for check in extra:
            check.result()
        mutants(pool, logs, root / "mutants", contract, lean, division_names, expected)
    duration = monotonic() - started
    print(f"Curated standard library checks completed in {duration:.2f}s.", flush=True)
    assert duration < 120, f"test:ir-stdlib exceeded its 120s budget ({duration:.2f}s)"


if __name__ == "__main__":
    main()
