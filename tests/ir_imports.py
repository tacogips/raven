"""Native selection and multi-package checks for the advanced IR fragment."""

from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from itertools import count
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import tempfile
from time import monotonic

ROOT = Path(__file__).resolve().parents[1]
ADV = "--fragment=advanced"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
NAMESPACE = "ImportGraph"
QUINT_MODULE = "import_graph"
LIMIT = 110
TIMEOUT = 1800
FIXED = {"zero": 8, "one": 10, "edge": 0, "max_byte": 6}
OS = platform.system().lower()
ARCH = {"aarch64": "arm64", "arm64": "arm64", "x86_64": "amd64", "amd64": "amd64"}[platform.machine().lower()]
OTHER_OS = "linux" if OS != "linux" else "darwin"
OTHER_ARCH = "amd64" if ARCH == "arm64" else "arm64"
COMMANDS = count(1)


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text.encode("utf-8"))
    return path


def run(logs, cwd, *argv, status=0, env=None):
    path = logs / f"{next(COMMANDS):03d}-{Path(argv[0]).name}.log"
    args = [str(arg) for arg in argv]
    full_env = os.environ.copy()
    full_env.pop("RAVEN_IR_NO_ODIN_CHECK", None)
    if env:
        full_env.update(env)
    started = monotonic()
    try:
        result = subprocess.run(args, cwd=cwd, env=full_env, capture_output=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired as error:
        path.write_bytes((error.stdout or b"") + (error.stderr or b""))
        raise AssertionError(f"Timed out after {TIMEOUT}s. Partial log {path}") from error
    path.write_bytes(
        f"{args!r}\nexit {result.returncode}, {monotonic() - started:.3f}s\n".encode()
        + result.stdout + result.stderr
    )
    assert result.returncode == status, f"Expected exit {status}, got {result.returncode}. Log {path}\n{path.read_text(errors='replace')}"
    return result.stdout, result.stderr


def ir(logs, work, command, *args, source="app", fragment=ADV, status=0, compiler=False):
    if compiler:
        binary = ROOT / "bin/raven-ir"
        env = {"RAVEN_SPEC_ROOT": str(ROOT / "tests/parity_native")}
    else:
        binary = ROOT / ".raven/raven-ir"
        env = {"RAVEN_IR_NO_ODIN_CHECK": "1"} if status else None
    return run(logs, work, binary, command, fragment, source, *args, status=status, env=env)


def compiler_workspace(work):
    # Reuse the prepared worker for CLI read commands while using the fixture
    # directory itself as the worker's canonical workspace.
    (work / ".raven").symlink_to((ROOT / ".raven").resolve(), target_is_directory=True)
    (work / "ir").symlink_to(ROOT / "ir", target_is_directory=True)


def diamond(work):
    sources = {
        "shared/main.odin": """package shared
Box :: struct { x: u8 }
Mark :: enum u8 { Zero, One }
K :: u8(3)
get :: proc(b: Box) -> u8 { return b.x }
""",
        "left/main.odin": """package left
import s "../shared"
@(private)
helper :: proc(x: u8) -> u8 { return x + s.K }
f :: proc(b: s.Box) -> u8 { return helper(s.get(b)) }
""",
        "right/main.odin": """package right
import "../shared"
@(private = "package")
helper :: proc(x: u8) -> u8 { return x + u8(5) }
f :: proc(b: shared.Box) -> u8 { return helper(shared.get(b)) }
""",
        "app/main.odin": """package app
import l "../left"
import r "../right"
import "../shared"
Box :: shared.Box
K :: shared.K
score :: proc(b: shared.Box) -> u8 { return l.f(b) + r.f(b) }
score_byte :: proc(x: u8) -> u8 {
    box := Box{x = x}
    return score(shared.Box{x = box.x})
}
mark :: proc(x: shared.Mark) -> shared.Mark { return x }
@(private)
marker :: proc() -> shared.Mark { return shared.Mark.One }
@(private)
read_k :: proc() -> u8 { return K }
@(private)
shadow :: proc() -> u8 {
    shared := Box{x = 1}
    return shared.x
}
@(private, raven_checked)
guarded :: proc(x: u8) -> u8 { return x + 1 }
zero :: proc() -> u8 { return score_byte(0) }
one :: proc() -> u8 { return score_byte(1) }
edge :: proc() -> u8 { return score_byte(124) }
max_byte :: proc() -> u8 { return score_byte(255) }
""",
        f"app/os_{OS}.odin": "package app\nNative_OS :: u8(1)\n",
        f"app/skip_{OTHER_OS}.odin": 'package app\nimport "."\ninvalid :: proc() { no_such_call() }\n',
        f"shared/keep_{OS}_{ARCH}.odin": "package shared\nNative_Pair :: u8(1)\n",
        f"shared/skip_{OS}_{OTHER_ARCH}.odin": 'package shared\nimport "../app"\ninvalid :: proc() { no_such_call() }\n',
        f"shared/arch_{ARCH}.odin": "package shared\nNative_Arch :: u8(1)\n",
        f"shared/cross_{OTHER_ARCH}.odin": 'package shared\nimport "../app"\n',
        "shared/directive.odin": f"/* nested /* package fake */ comment */\r\n#+build {OTHER_ARCH}, {ARCH} /* target */\r\npackage shared\r\nDirective :: u8(1)\r\n",
        "app/negation.odin": f"// #+build bogus\n#+build !{OTHER_OS} // native only\npackage app\nNegation :: u8(1)\n",
        "app/skip_tag.odin": f"#+build {OTHER_OS}\npackage app\nimport \".\"\ninvalid :: proc() {{ no_such_call() }}\n",
        "shared/guard.odin": f'#+build {OTHER_OS}\npackage shared\nimport "core:os"\n',
    }
    if OS in {"darwin", "linux"}:
        sources["app/common_unix.odin"] = "package app\nUnix :: u8(1)\n"
    for path, content in sources.items():
        write(work / path, content)
    return {
        str(Path("..") / path) if not path.startswith("app/") else path.removeprefix("app/"):
            sha256(content.encode()).hexdigest()
        for path, content in sources.items()
        if not any(skip in path for skip in ("skip_", "cross_", "guard.odin"))
    }


def extract(logs, work):
    for backend, filename, module in (
        ("quint", f"{QUINT_MODULE}.qnt", QUINT_MODULE),
        ("lean", f"{NAMESPACE}.lean", NAMESPACE),
    ):
        ir(logs, work, f"extract-{backend}", "--module", module, "-o", filename)
        ir(logs, work, f"check-{backend}", "--module", module, filename, compiler=True)


def contracts(work):
    cases = {"zero": 0, "one": 1, "edge": 124, "max_byte": 255}
    qnt = [f'module independent {{\n  import {QUINT_MODULE}.* from "./{QUINT_MODULE}"']
    lean = [f"import {NAMESPACE}"]
    for name, value in cases.items():
        qnt.append(f'  run {name}Test = assert(score_byte({value}) == {{ ret: {FIXED[name]}, fault: "" }})')
        lean.append(f"#guard match {NAMESPACE}.score_byte {value} with | .ok n => n == {FIXED[name]} | .error _ => false")
    write(work / "independent.qnt", "\n".join([*qnt, "}", ""]))
    write(work / "Independent.lean", "\n".join([*lean, ""]))


def quint_test(logs, work, file, main, pattern, status=0):
    out, err = run(logs, work, "quint", "test", file, "--main", main, "--match", pattern,
                   "--backend", "rust", "--seed", "7", status=status)
    return (out + err).decode()


def generate_vectors(logs, work):
    for backend, file, module, extra, directory in (
        ("quint", f"{QUINT_MODULE}_vectors.qnt", QUINT_MODULE, [], "q"),
        ("lean", "Vectors.lean", NAMESPACE, ["--import", NAMESPACE], "l"),
    ):
        (work / directory).mkdir(exist_ok=True)
        ir(logs, work, f"{backend}-vectors", "--module", module, *extra,
           "--seed", "7", "--count", "8", "--native", f"{directory}/driver",
           "--native-import", "../app", "-o", file)
    assert (work / "q/driver.expected").read_bytes() == (work / "l/driver.expected").read_bytes()
    assert (work / "q/driver.odin").read_bytes() == (work / "l/driver.odin").read_bytes()


def native(logs, work, fixed):
    source = (work / "q/driver.odin").read_text()
    assert 'import p "../app"' in source and 'import d1 "../shared"' in source
    assert not re.search(r"p\.RvnDep|// (?:RvnDep|marker|read_k|guarded|shadow)", source)
    run(logs, work, "odin", "check", "q", ATTR, "-vet")
    run(logs, work, "odin", "build", "q", ATTR, "-o:none", "-out:q/replay")
    out, _ = run(logs, work, str(work / "q/replay"), "all")
    expected = (work / "q/driver.expected").read_bytes()
    assert out == expected and out, (expected, out)
    procedures = re.findall(r"v_(\d+) :: proc\(\) \{ // (\w+)", source)
    rows = out.decode().splitlines()
    assert len(rows) == len(procedures) == 12 * 7
    for i, ((index, name), row) in enumerate(zip(procedures, rows, strict=True)):
        assert int(index) == i and re.fullmatch(rf"{i} R:\d+", row), row
        if name in fixed:
            assert row == f"{i} R:{fixed[name]}", row
    assert set(fixed) <= {name for _, name in procedures}


def positive(logs, work, lean_bin):
    hashes = diamond(work)
    compiler_workspace(work)
    ir(logs, work, "check", compiler=True)
    obligations, _ = ir(logs, work, "obligations", compiler=True)
    assert b"guarded" in obligations, obligations
    dump, _ = ir(logs, work, "dump")
    mod = json.loads(dump)
    assert {item["name"]: item["sha256"] for item in mod["files"]} == hashes, mod["files"]
    assert len(mod["files"]) == len(hashes)
    assert [p["name"] for p in mod["procs"] if p["name"].endswith("_get")] == ["RvnDep1_get"]
    helpers = [p for p in mod["procs"] if p["name"].endswith("_helper")]
    assert [p["name"] for p in helpers] == ["RvnDep2_helper", "RvnDep3_helper"]
    assert [p["span"].split(":")[0] for p in helpers] == ["../left/main.odin", "../right/main.odin"]
    assert len([s for s in mod["structs"] if s["name"] == "RvnDep1_Box"]) == 1

    extract(logs, work)
    model_files = {f: (work / f).read_bytes() for f in (f"{QUINT_MODULE}.qnt", f"{NAMESPACE}.lean")}
    with (work / "app/skip_tag.odin").open("ab") as stream:
        stream.write(b"// changed skipped file\n")
    assert ir(logs, work, "dump")[0] == dump
    relocated = work.parent / "relocated"
    for package in ("app", "left", "right", "shared"):
        shutil.copytree(work / package, relocated / package)
    assert ir(logs, relocated, "dump")[0] == dump
    for backend, module, file in (
        ("quint", QUINT_MODULE, f"{QUINT_MODULE}.qnt"),
        ("lean", NAMESPACE, f"{NAMESPACE}.lean"),
    ):
        assert ir(logs, relocated, f"extract-{backend}", "--module", module)[0] == model_files[file]
    contracts(work)
    generate_vectors(logs, work)
    lean_env = {"LEAN_PATH": str(work)}
    run(logs, work, lean_bin, "-o", f"{NAMESPACE}.olean", f"{NAMESPACE}.lean", env=lean_env)
    with ThreadPoolExecutor(max_workers=3) as pool:
        quint = pool.submit(quint_test, logs, work, f"{QUINT_MODULE}_vectors.qnt",
                            f"{QUINT_MODULE}_vectors", "vec_.*")
        lean = pool.submit(run, logs, work, lean_bin, "Vectors.lean", env=lean_env)
        odin = pool.submit(native, logs, work, FIXED)
        assert "vec_score" in quint.result()
        lean.result()
        odin.result()
    assert "zeroTest" in quint_test(logs, work, "independent.qnt", "independent", ".*Test")
    run(logs, work, lean_bin, "Independent.lean", env=lean_env)

    leaf = work / "shared/main.odin"
    clean = leaf.read_text()
    write(leaf, clean.replace("u8(3)", "u8(4)"))
    for backend, module, file in (
        ("quint", QUINT_MODULE, f"{QUINT_MODULE}.qnt"),
        ("lean", NAMESPACE, f"{NAMESPACE}.lean"),
    ):
        _, err = ir(logs, work, f"check-{backend}", "--module", module, file, status=1, compiler=True)
        assert b"stale" in err and b"../shared/main.odin sha256=" in err, err
    extract(logs, work)
    generate_vectors(logs, work)
    native(logs, work, {key: (value + 1) % 256 for key, value in FIXED.items()})
    run(logs, work, lean_bin, "-o", f"{NAMESPACE}.olean", f"{NAMESPACE}.lean", env=lean_env)
    qnt_fail = quint_test(logs, work, "independent.qnt", "independent", "^zeroTest$", status=1)
    assert "zeroTest" in qnt_fail and "Assert" in qnt_fail, qnt_fail
    out, err = run(logs, work, lean_bin, "Independent.lean", status=1, env=lean_env)
    failures = (out + err).decode().splitlines()
    assert [int(m.group(1)) for line in failures
            if (m := re.match(r"Independent.lean:(\d+):\d+: error:.*", line))] == [2, 3, 4, 5], failures
    assert sum("did not evaluate to `true`" in line for line in failures) == 4, failures
    write(leaf, clean)

    guard = work / "shared/guard.odin"
    clean_guard = guard.read_text()
    write(guard, clean_guard.replace(f"#+build {OTHER_OS}", f"#+build !{OTHER_OS}"))
    refusal(logs, work, "E_IMPORT", "../shared/guard.odin", 3, "core:os")
    write(guard, clean_guard)
    assert ir(logs, work, "dump", compiler=True)[0] == dump
    extract(logs, work)
    for file, model in model_files.items():
        assert (work / file).read_bytes() == model
    print("Diamond baseline and two source controls passed (84 native rows per variant).")


def refusal(logs, work, code, filename, line, message="", *, source="app", fragment=ADV):
    output = work / "must-not-exist.qnt"
    _, out = ir(logs, work, "extract-quint", "-o", output, source=source, fragment=fragment, status=1)
    text = out.decode()
    assert re.search(rf"{re.escape(filename)}:{line}:\d+: error\[{code}\]", text), text
    assert message in text and not output.exists(), text


def negative(logs, workspace):
    dependency = "package dep\nK :: u8(1)\n"
    cases = [
        ("self", 'package app\nimport "."\n', {}, "E_IMPORT", "main.odin", 2, ". -> ."),
        ("cycle", 'package app\nimport "../dep"\n', {"dep/main.odin": 'package dep\nimport "../app"\n'},
         "E_IMPORT", "../dep/main.odin", 2, ". -> ../dep -> ."),
        ("missing", 'package app\nimport "../absent"\n', {}, "E_IMPORT", "main.odin", 2, "missing"),
        ("escape", 'package app\nimport "../../outside"\n', {}, "E_IMPORT", "main.odin", 2, "escapes"),
        ("path-vendor", 'package app\nimport "../vendor/pkg"\n', {}, "E_IMPORT", "main.odin", 2, "vendor"),
        ("absolute", 'package app\nimport "/outside"\n', {}, "E_IMPORT", "main.odin", 2, "relative"),
        ("os", 'package app\nimport "core:os"\n', {}, "E_IMPORT", "main.odin", 2, "core:os"),
        ("sys", 'package app\nimport "core:sys/posix"\n', {}, "E_IMPORT", "main.odin", 2, "core:sys/posix"),
        ("vendor-collection", 'package app\nimport "vendor:example"\n', {}, "E_IMPORT", "main.odin", 2, "vendor:example"),
        ("foreign", 'package app\nforeign import lib "system:foo"\n', {}, "E_FOREIGN", "main.odin", 2, ""),
        ("private", 'package app\nimport "../dep"\nK :: dep.K\n',
         {"dep/main.odin": "package dep\n@(private) K :: u8(1)\n"}, "E_IMPORT", "main.odin", 3, "accessible"),
        ("private-file", 'package app\nimport "../dep"\n',
         {"dep/main.odin": 'package dep\n@(private="file") K :: u8(1)\n'},
         "E_ATTRIBUTE", "../dep/main.odin", 2, "private"),
        ("unknown-member", 'package app\nimport "../dep"\nK :: dep.Absent\n',
         {"dep/main.odin": dependency}, "E_IMPORT", "main.odin", 3, "Absent"),
        ("alias-leak", 'package app\nimport a "../dep"\n',
         {"dep/main.odin": dependency, "app/use.odin": "package app\nK :: a.K\n"},
         "E_UNKNOWN_IDENT", "use.odin", 2, "a"),
        ("duplicate", 'package app\nimport a "../dep"\nimport a "../dep"\n',
         {"dep/main.odin": dependency}, "E_IMPORT", "main.odin", 3, "duplicate"),
        ("generic", 'package app\nimport "../dep"\n',
         {"dep/main.odin": "package dep\nidentity :: proc(x: $T) -> T { return x }\n"},
         "E_GENERIC_SPEC", "../dep/main.odin", 2, "generic"),
        ("package-name", 'package app\nimport "../dep"\n',
         {"dep/main.odin": dependency, "dep/second.odin": "package different\n"},
         "E_PARSE", "../dep/second.odin", 1, "differs"),
        ("global", 'package app\nimport "../dep"\n',
         {"dep/main.odin": "package dep\nx: u8\n"}, "E_GLOBAL_VAR", "../dep/main.odin", 2, ""),
        ("pointer", 'package app\nimport "../dep"\n',
         {"dep/main.odin": "package dep\nset :: proc(x: ^u8) { x^ = 1 }\n"},
         "E_IMPORT", "../dep/main.odin", 2, "pointer"),
        ("mutation", 'package app\nimport "../dep"\n',
         {"dep/main.odin": "package dep\nset :: proc(x: []u8) { x[0] = 1 }\n"},
         "E_IMPORT", "../dep/main.odin", 2, "slice"),
        ("tag", f"// comment\n#+build {OS}, unknown_tag\npackage app\n", {},
         "E_UNSUPPORTED_SYNTAX", "main.odin", 2, "alternative"),
        ("tag-empty", f"#+build {OS},\npackage app\n", {}, "E_UNSUPPORTED_SYNTAX", "main.odin", 1, "alternative"),
        ("tag-compound", f"#+build {OS} {ARCH}\npackage app\n", {}, "E_UNSUPPORTED_SYNTAX", "main.odin", 1, "alternative"),
        ("tag-malformed-second", f"#+build {OS}\n#+build {ARCH}, unknown_tag\npackage app\n", {},
         "E_UNSUPPORTED_SYNTAX", "main.odin", 2, "alternative"),
        ("tag-malformed-package", f"#+build {OTHER_OS}\npackage ?\n", {},
         "E_UNSUPPORTED_SYNTAX", "main.odin", 2, "header"),
        ("tag-project", "#+build-project-name example\npackage app\n", {},
         "E_UNSUPPORTED_SYNTAX", "main.odin", 1, "directive"),
        ("empty", f"#+build {OTHER_OS}\npackage app\n", {}, "E_IO", ".", 1, "no selected"),
    ]
    for name, app, extras, code, filename, line, message in cases:
        work = workspace / name
        write(work / "raven.json", "{}")
        write(work / "app/main.odin", app)
        for path, text in extras.items():
            write(work / path, text)
        refusal(logs, work, code, filename, line, message)
    work = workspace / "links"
    write(work / "real/main.odin", dependency)
    write(work / "app/main.odin", 'package app\nimport "../dep"\n')
    (work / "dep").symlink_to("real", target_is_directory=True)
    refusal(logs, work, "E_IMPORT", "main.odin", 2, "symlinked")
    (work / "dep").unlink()
    (work / "dep").mkdir()
    (work / "dep/main.odin").symlink_to("../real/main.odin")
    refusal(logs, work, "E_IO", "../dep/main.odin", 1, "symlink")
    refusal(logs, workspace / "os", "E_IMPORT", "main.odin", 2, fragment="--fragment=core")
    refusal(logs, workspace / "tag", "E_UNSUPPORTED_SYNTAX", "main.odin", 1, fragment="--fragment=core")
    work = workspace / "explicit"
    single = write(work / f"single_{OTHER_OS}.odin", "package app\nf :: proc() -> u8 { return 1 }\n")
    compiler_workspace(work)
    ir(logs, work, "check", source=single.name, compiler=True)
    write(work / "app/main.odin", """package app
import "raven:spec"
walk :: proc(n: u32) -> u32 {
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        i += 1
    }
    return i
}
""")
    ir(logs, work, "check", compiler=True)
    print(f"{len(cases) + 4} refusal cases, explicit-file selection and the annotation import passed.")


def main():
    started = monotonic()
    assert OS in {"darwin", "linux", "windows"}, OS
    scratch = Path(tempfile.mkdtemp(prefix="ir-imports-", dir=ROOT / ".raven")).resolve()
    logs = scratch / "logs"
    logs.mkdir()
    print(f"IR imports evidence: {logs}", flush=True)
    lean, _ = run(logs, ROOT, "mise", "which", "lean")
    positive(logs, scratch / "diamond", lean.decode().strip())
    negative(logs, scratch / "negative")
    elapsed = monotonic() - started
    print(f"IR import suite took {elapsed:.2f}s.", flush=True)
    assert elapsed <= LIMIT, f"IR import suite exceeded {LIMIT}s"


if __name__ == "__main__":
    main()
