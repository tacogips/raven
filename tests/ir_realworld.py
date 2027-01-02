"""Compare advanced IR lowering with native Odin and both formal backends."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
from time import monotonic

from ir_imports import ADV, ARCH, ATTR, OS, OTHER_ARCH, OTHER_OS, ROOT, quint_test, run, write

ENTRY = "tree/a/b"
ROWS_PER_WRAPPER = 12  # Eight seeded cases plus four boundary rows.
MODELS = (("quint", "world", "world.qnt"), ("lean", "World", "World.lean"))

MAIN = """package entry
import parent ".."
import sibling "../c"

Mark :: enum u8 { Off, On }
Inner :: struct { mark: Mark, active: bool }
Record :: struct { first: u8, inner: Inner, last: [2]u8 }

package_score :: proc() -> u8 { return sibling.bump(parent.Three) }

@(private)
record :: proc(first, last: u8) -> Record {
    return Record{first, Inner{Mark.On, true}, [2]u8{6, last}}
}

@(private)
records :: proc(first, last: u8, unequal: bool) -> bool {
    a := record(1, 2)
    b := record(first, last)
    if unequal { return a != b }
    return a == b
}

record_equal :: proc() -> bool { return records(1, 2, false) }
record_equal_ne :: proc() -> bool { return records(1, 2, true) }
record_first :: proc() -> bool { return records(3, 2, false) }
record_first_ne :: proc() -> bool { return records(3, 2, true) }
record_last :: proc() -> bool {
    a := record(1, 2)
    b := record(1, 3)
    return a == b && b.first == 1 // equality witness
}
record_last_ne :: proc() -> bool { return records(1, 3, true) }

@(private)
arrays :: proc(first, last: u8, unequal: bool) -> bool {
    a := [3]u8{1, 2, 3}
    b := [3]u8{first, 2, last}
    if unequal { return a != b }
    return a == b
}

array_equal :: proc() -> bool { return arrays(1, 3, false) }
array_equal_ne :: proc() -> bool { return arrays(1, 3, true) }
array_first :: proc() -> bool { return arrays(9, 3, false) }
array_first_ne :: proc() -> bool { return arrays(9, 3, true) }
array_last :: proc() -> bool { return arrays(1, 9, false) }
array_last_ne :: proc() -> bool { return arrays(1, 9, true) }
computed :: proc() -> bool { return record(1, 2) == record(1, 2) }

@(private)
priority :: proc(x: u8) -> u8 {
    switch {
    case x < 2: return 10
    case:
        return 30
    case x == 1: return 20
    }
}

priority_zero :: proc() -> u8 { return priority(0) }
priority_one :: proc() -> u8 { return priority(1) }
priority_two :: proc() -> u8 { return priority(2) }

@(private, raven_checked)
guarded :: proc(x, divisor: u8) -> u8 {
    switch {
    case x < 2: return 50
    case x == 2, u8(10) / divisor == 2: return 60
    }
    return 70
}

skipped :: proc() -> u8 { return guarded(1, 0) }
comma_skipped :: proc() -> u8 { return guarded(2, 0) }
guard_reached :: proc() -> u8 { return guarded(3, 5) }
no_match :: proc() -> u8 { return guarded(3, 2) }

initialized :: proc() -> u8 {
    switch x := package_score(); x {
    case 7: return 40
    case: return 90
    }
}
"""

FIXED = {
    "package_score": 7,
    "record_equal": True, "record_equal_ne": False,
    "record_first": False, "record_first_ne": True,
    "record_last": False, "record_last_ne": True,
    "array_equal": True, "array_equal_ne": False,
    "array_first": False, "array_first_ne": True,
    "array_last": False, "array_last_ne": True,
    "computed": True,
    "priority_zero": 10, "priority_one": 10, "priority_two": 30,
    "skipped": 50, "comma_skipped": 60, "guard_reached": 60, "no_match": 70,
    "initialized": 40,
}


def fixture(work):
    write(work / "tree/raven.json", "{}\n")
    write(work / "tree/a/parent.odin", "package parent\nThree :: u8(3)\n")
    write(work / "tree/a/c/bump.odin", "package sibling\nbump :: proc(x: u8) -> u8 { return x + Four }\n")
    write(work / "tree/a/c/four.odin",
          f"#+build {OS}\n#+build {ARCH}\n#+private package\n#+vet unused\npackage sibling\nFour :: u8(4)\n")
    for name, tag in (("first", f"{OTHER_OS}\n#+build {ARCH}"),
                      ("second", f"{OS}\n#+build {OTHER_ARCH}")):
        write(work / ENTRY / f"skip_{name}.odin",
              f"#+build {tag}\npackage entry\nimport \".\"\ninvalid %%%\n")
    write(work / ENTRY / "ignored.odin", "#+ignore\npackage entry\nignored %%%\n")
    for i in (1, 2):
        write(work / ENTRY / f"hidden_{i}.odin", f"""#+private file
package entry
Secret :: u8({i})
local :: proc() -> u8 {{ return Secret }}
hidden :: proc() -> u8 {{ return local() }}
""")
    return write(work / ENTRY / "main.odin", MAIN)


def ir(logs, work, command, *options, source=ENTRY, status=0, fragment=ADV):
    return run(logs, work, ROOT / ".raven/raven-ir", command, fragment, source, *options, status=status)


def refuse(logs, work, code, file, line, *options, source=ENTRY, fragment=ADV):
    _, err = ir(logs, work, "check", *options, source=source, status=1, fragment=fragment)
    assert re.search(rf"{re.escape(file)}:{line}:\d+: error\[{code}\]", err.decode()), err


def atom(value):
    return str(value).lower()


def contracts(work):
    quint = ['module independent {\n  import world.* from "./world"']
    lean = ["import World"]
    for name, value in FIXED.items():
        quint.append(f'  run {name}Test = assert({name} == {{ ret: {atom(value)}, fault: "" }})')
        lean.append(f"theorem {name}_witness : World.{name} = .ok {atom(value)} := by rfl")
    quint.append('  run reachedFaultTest = assert(guarded(3, 0).fault == "Div_By_Zero")')
    lean.append("theorem reached_fault : World.guarded 3 0 = .error .Div_By_Zero := by rfl")
    write(work / "independent.qnt", "\n".join([*quint, "}", ""]))
    return write(work / "Independent.lean", "\n".join([*lean, ""]))


def extract(logs, work):
    for backend, module, filename in MODELS:
        ir(logs, work, f"extract-{backend}", "--workspace-root", "tree", "--module", module, "-o", filename)
        ir(logs, work, f"check-{backend}", "--workspace-root", "tree", "--module", module, filename)


def vector_files(logs, work):
    for backend, module, _ in MODELS:
        (work / backend).mkdir()
        outfile = "world_vectors.qnt" if backend == "quint" else "Vectors.lean"
        imports = [] if backend == "quint" else ["--import", module]
        ir(logs, work, f"{backend}-vectors", "--workspace-root", "tree", "--module", module,
           *imports, "--seed", "7", "--count", "8", "--native", f"{backend}/driver",
           "--native-import", f"../{ENTRY}", "-o", outfile)
    for file in ("driver.expected", "driver.odin"):
        assert (work / "quint" / file).read_bytes() == (work / "lean" / file).read_bytes(), file
    source = (work / "quint/driver.odin").read_text()
    expected = (work / "quint/driver.expected").read_bytes()
    names = re.findall(r"v_(\d+) :: proc\(\) \{ // (\w+)", source)
    rows = {}
    for (index, name), row in zip(names, expected.decode().splitlines(), strict=True):
        assert row.startswith(f"{index} R:"), row
        rows.setdefault(name, []).append(row.split(" R:", 1)[1])
    assert set(rows) == set(FIXED), rows.keys()
    assert all(len(values) == ROWS_PER_WRAPPER for values in rows.values()), rows
    return expected, rows


def native(logs, work, expected):
    run(logs, work, "odin", "check", "quint", "-vet", ATTR)
    run(logs, work, "odin", "build", "quint", "-o:none", ATTR, "-out:quint/replay")
    actual, _ = run(logs, work, work / "quint/replay", "all")
    assert actual == expected and actual, (expected, actual)


def lean_proof(logs, work, lean, theorem=None):
    env = {
        "LEAN_PATH": str(work),
        "PATH": os.pathsep.join((str(lean.parent), os.environ["PATH"])),
        "RAVEN_LEAN_SRC": str(work),
        "RAVEN_LEAN_OLEAN": str(work / "olean"),
    }
    run(logs, work, lean, "-DwarningAsError=true", "-o", "World.olean", "World.lean", env=env)
    if theorem is None:
        run(logs, work, lean, "-DwarningAsError=true", "Vectors.lean", env=env)
    out, err = run(logs, work, ROOT / "bin/raven-lean", "prove", "Independent.lean", env=env,
                   status=0 if theorem is None else 1)
    if theorem is None:
        assert b"definition audit ok" in out + err and b"axiom audit ok" in out + err
    else:
        line = next(i for i, text in enumerate((work / "Independent.lean").read_text().splitlines(), 1)
                    if text.startswith(f"theorem {theorem}_witness "))
        errors = [text for text in (out + err).decode().splitlines() if "error:" in text]
        assert len(errors) == 1 and re.search(
            rf"Independent\.lean:{line}:\d+: error:.*rfl.*failed", errors[0]), errors


def clean(logs, work, lean):
    fixture(work)
    run(logs, ROOT, ROOT / "bin/raven-ir", "check", ADV, work / ENTRY, "--workspace-root", work / "tree",
        env={"RAVEN_SPEC_ROOT": str(ROOT / "tests/parity_native")})
    ir(logs, work, "check")
    obligations, _ = ir(logs, work, "obligations", "--workspace-root", "tree")
    assert b"Div_Nonzero" in obligations and b"guarded" in obligations, obligations
    dump, _ = ir(logs, work.parent, "dump", source=work / ENTRY)
    assert ir(logs, work / "tree/a", "dump", source="b")[0] == dump
    assert ir(logs, work, "dump", "--workspace-root", "tree")[0] == dump
    mod = json.loads(dump)
    assert not {"ignored.odin", "skip_first.odin", "skip_second.odin"} & {f["name"] for f in mod["files"]}
    procs = {p["name"]: p for p in mod["procs"]}
    hidden = sorted(name for name in procs if name.endswith("_hidden"))
    assert len(hidden) == 2
    for name in hidden:
        assert name.removesuffix("hidden") + "local" in json.dumps(procs[name]), procs[name]
    assert sum(name.startswith("RvnValueEq") for name in procs) == 1, procs.keys()
    extract(logs, work)
    run(logs, work, "quint", "typecheck", "world.qnt")
    proof = contracts(work)
    expected, rows = vector_files(logs, work)
    assert {name: set(values) for name, values in rows.items()} == {name: {atom(v)} for name, v in FIXED.items()}
    with ThreadPoolExecutor(max_workers=3) as pool:
        q = pool.submit(quint_test, logs, work, "world_vectors.qnt", "world_vectors", "vec_.*")
        l = pool.submit(lean_proof, logs, work, lean)
        n = pool.submit(native, logs, work, expected)
        l.result()
        n.result()
        quint = q.result()
    assert set(re.findall(r"vec_(\w+)_\d+", quint)) == set(FIXED), quint
    lean_suite = (work / "Vectors.lean").read_text()
    assert {name for name in FIXED if f"-- {name}\n#guard " in lean_suite} == set(FIXED)
    assert lean_suite.count("\n#guard ") == len(FIXED) * ROWS_PER_WRAPPER
    result = quint_test(logs, work, "independent.qnt", "independent", ".*Test")
    assert all(f"{name}Test" in result for name in FIXED) and "reachedFaultTest" in result
    return proof


def controls(logs, clean_work, proof, lean):
    changes = (
        ("record_last", "return a == b && b.first == 1 // equality witness", "return a == a && b.first == 1 // equality witness", True),
        ("priority_one", "case x < 2: return 10\n    case:\n        return 30\n    case x == 1: return 20",
         "case x == 1: return 20\n    case:\n        return 30\n    case x < 2: return 10", 20),
    )

    def mutant(witness, old, new, value):
        work = clean_work.parent / witness
        main = fixture(work)
        assert MAIN.count(old) == 1
        write(main, MAIN.replace(old, new))
        run(logs, work, "odin", "check", ENTRY, "-no-entry-point", ATTR)
        extract(logs, work)
        shutil.copyfile(clean_work / "independent.qnt", work / "independent.qnt")
        shutil.copyfile(proof, work / proof.name)
        expected, rows = vector_files(logs, work)
        actual = dict(FIXED, **{witness: value})
        assert {name: set(values) for name, values in rows.items()} == {name: {atom(v)} for name, v in actual.items()}
        native(logs, work, expected)
        failure = quint_test(logs, work, "independent.qnt", "independent", f"^{witness}Test$", status=1)
        assert f"{witness}Test" in failure and "Assertion failed" in failure, failure
        lean_proof(logs, work, lean, theorem=witness)
        print(f"{witness}: native and evaluator changed from {FIXED[witness]} to {value}; unchanged Quint and Lean contracts failed.")

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = [pool.submit(mutant, *change) for change in changes]
        for result in results:
            result.result()


def selection_and_paths(logs, work):
    for name in ("ignored", "skip_first", "skip_second"):
        file = work / ENTRY / f"{name}.odin"
        write(file, file.read_text() + "\n// did not select\n")
    for backend, module, filename in MODELS:
        ir(logs, work, f"check-{backend}", "--module", module, filename)
    four = work / "tree/a/c/four.odin"
    selected = four.read_text()
    write(four, selected.replace("u8(4)", "u8(5)"))
    for backend, module, filename in MODELS:
        _, err = ir(logs, work, f"check-{backend}", "--module", module, filename, status=1)
        assert b"stale" in err and b"../c/four.odin sha256=" in err, err
    write(four, selected)

    marker = work / "tree/raven.json"
    marker.unlink()
    git = work / "tree/.git"
    git.mkdir()
    ir(logs, work.parent, "check", source=work / ENTRY)
    git.rmdir()
    write(git, "gitdir: elsewhere\n")
    ir(logs, work.parent, "check", source=work / ENTRY)
    nested = write(work / ENTRY / "raven.json", "{}")
    refuse(logs, work, "E_IMPORT", "main.odin", 2)
    ir(logs, work, "check", "--workspace-root", "tree")
    nested.unlink()
    git.unlink()
    ir(logs, work / "tree", "check", source="a/b")
    outside = work.parent / "outside"
    outside.mkdir()
    refuse(logs, outside, "E_IMPORT", "main.odin", 2, source=work / ENTRY)
    write(marker, "{}")

    (work / "entry-link").symlink_to(ENTRY, target_is_directory=True)
    refuse(logs, work, "E_IMPORT", "entry-link", 1, source="entry-link")
    refuse(logs, work, "E_IMPORT", "entry-link/../b", 1, source="entry-link/../b")
    (work / "tree-link").symlink_to("tree", target_is_directory=True)
    for override in ("tree/a/c", "tree-link", "tree-link/../tree", "absent"):
        refuse(logs, work, "E_IMPORT", ENTRY, 1, "--workspace-root", override)
    marker.unlink()
    marker.symlink_to("a/parent.odin")
    refuse(logs, work, "E_IMPORT", ENTRY, 1)
    marker.unlink()
    write(marker, "{}")
    refuse(logs, work, "E_IMPORT", "main.odin", 1, "--workspace-root", "tree", source=f"{ENTRY}/main.odin")

    (work / "tree/a/hop").symlink_to("c", target_is_directory=True)
    (work / "tree/a/vendor").mkdir()
    for backend, _, _ in MODELS:
        out, err = ir(logs, work, f"extract-{backend}", source="tree/a/vendor/../b", status=1)
        assert b"error[E_IMPORT]" in err and not out, (out, err)
    main = work / ENTRY / "main.odin"
    for path in ("../hop/../c", "../vendor/../c", "../../../tree/a/c", "."):
        write(main, MAIN.replace('"../c"', f'"{path}"'))
        refuse(logs, work, "E_IMPORT", "main.odin", 3)
    write(main, MAIN)
    source_link = work / ENTRY / "z_link.odin"
    source_link.symlink_to("main.odin")
    refuse(logs, work, "E_IO", "z_link.odin", 1)
    source_link.unlink()
    for flags in (["--workspace-root"], ["--workspace-root", ""], ["--workspace-root", "--checked"],
                  ["--workspace-root", "tree", "--workspace-root", "tree"]):
        ir(logs, work, "check", *flags, status=2)
    ir(logs, work, "check", "--workspace-root", "tree", fragment="--fragment=core", status=2)


def refusals(logs, workspace):
    cases = [
        ("mismatch-array", "f :: proc(a: [2]u8, b: [3]u8) -> bool { return a == b }", "E_TYPE_MISMATCH", 2),
        ("mismatch-record", "A :: struct { x: u8 }\nB :: struct { x: u8 }\nf :: proc(a: A, b: B) -> bool { return a == b }", "E_TYPE_MISMATCH", 4),
        ("slice-field", "A :: struct { x: []u8 }\nf :: proc(a: A, b: A) -> bool { return a == b }", "E_SLICE_FIELD", 2),
        ("slice-values", "f :: proc(a, b: []u8) -> bool { return a == b }", "E_TYPE_MISMATCH", 2),
        ("slice-snapshot", "RAVEN_SLICE_CAP :: u32(4)\nA :: struct { x: []u8 }\n"
         "f :: proc() -> bool { a := [2]u8{1, 2}; x := A{x = a[0:2]}; y := A{x = a[0:2]}; return x == y }",
         "E_TYPE_MISMATCH", 4),
        ("expansion", "f :: proc(a, b: [65][65]u8) -> bool { return a == b }", "E_UNSUPPORTED_SYNTAX", 2),
        ("order", "f :: proc(a, b: [2]u8) -> bool { return a < b }", "E_TYPE_MISMATCH", 2),
        ("guard", "f :: proc(x: u8) { switch { case x: } }", "E_TYPE_MISMATCH", 2),
        ("default", "f :: proc() { switch { case: \ncase: } }", "E_SWITCH_DUPLICATE", 3),
        ("init-scope", "f :: proc() -> u8 { switch x := u8(1); x { case: }\nreturn x }", "E_UNKNOWN_IDENT", 3),
        ("label", "f :: proc() { again: switch { case: } }", "E_UNSUPPORTED_SYNTAX", 2),
        ("break", "f :: proc() { switch { case: break } }", "E_BRANCH", 2),
        ("fallthrough", "f :: proc(x: bool) { switch { case x: fallthrough; case: } }", "E_BRANCH", 2),
        ("tagged-exhaustiveness", "f :: proc() { switch x := u8(0); x { case 0: } }",
         "E_SWITCH_NON_EXHAUSTIVE", 2),
        ("init-assignment", "f :: proc(x: u8) { y := x; switch y = 1; y { case: } }", "E_UNSUPPORTED_SYNTAX", 2),
    ]
    for name, body, code, line in cases:
        work = workspace / name
        write(work / "main.odin", f"package entry\n{body}\n")
        refuse(logs, work, code, "main.odin", line, source=".")
    work = workspace / "core"
    for code, body, line in (
        ("E_TYPE_MISMATCH", "A :: struct { x: u8 }\nf :: proc(a, b: A) -> bool { return a == b }", 3),
        ("E_UNSUPPORTED_SYNTAX", "f :: proc() { switch { case: } }", 2),
        ("E_UNSUPPORTED_SYNTAX", "f :: proc() { switch x := u8(1); x { case: } }", 2),
    ):
        write(work / "main.odin", f"package entry\n{body}\n")
        refuse(logs, work, code, "main.odin", line, source=".", fragment="--fragment=core")

    work = workspace / "vis"
    main = fixture(work)
    for reference, code in (("sibling.Four", "E_IMPORT"), ("Secret", "E_UNKNOWN_IDENT")):
        write(main, "package entry\nimport sibling \"../c\"\nf :: proc() -> u8 { return " + reference + " }\n")
        refuse(logs, work, code, "main.odin", 3)
        out, err = run(logs, work, "odin", "check", ENTRY, "-no-entry-point", ATTR, status=1)
        assert re.search(rb"main\.odin[(:]3:", out + err), (out, err)
        assert reference.split(".")[-1].encode() in out + err, (out, err)
    single = workspace / "single"
    write(single / "main.odin", """#+private file
package entry
Value :: u8(1)
read :: proc() -> u8 { return Value }
""")
    ir(logs, single, "check", source="main.odin")
    ir(logs, single, "check", source=".")
    write(single / "use.odin", "package entry\nuse :: proc() -> u8 { return read() }\n")
    refuse(logs, single, "E_UNKNOWN_CALL", "use.odin", 2, source=".")
    work = workspace / "headers"
    for directive in ("#+private public", "#+ignore more", "#+unknown", f"#+build {OTHER_OS}\n#+build typo",
                      "#+private file\n#+private package"):
        header = write(work / "main.odin", f"{directive}\npackage entry\n")
        refuse(logs, work, "E_UNSUPPORTED_SYNTAX", header.name, directive.count("\n") + 1, source=".")


def main():
    started = monotonic()
    scratch = Path(tempfile.mkdtemp(prefix="ir-realworld-", dir=ROOT / ".raven")).resolve()
    logs = scratch / "logs"
    logs.mkdir()
    print(f"IR real-world evidence: {logs}", flush=True)
    work = scratch / "clean"
    lean_path, _ = run(logs, ROOT, "mise", "which", "lean")
    lean = Path(lean_path.decode().strip())
    proof = clean(logs, work, lean)
    selection_and_paths(logs, work)
    refusals(logs, scratch / "refused")
    controls(logs, work, proof, lean)
    elapsed = monotonic() - started
    print(f"{len(FIXED)} exported wrappers, {len(FIXED) * ROWS_PER_WRAPPER} rows across four executions, two source controls in {elapsed:.2f}s.")
    assert elapsed <= 120, f"IR real-world suite exceeded 120s ({elapsed:.2f}s)"


if __name__ == "__main__":
    main()
