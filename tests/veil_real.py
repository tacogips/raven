"""Exercise the pinned Veil and Rust evaluator with real Quint output."""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

from _port_base_common import ROOT, Harness, base_env, verify_state_count, veil_home
from java_free import trap_java

RAVEN = Path(os.environ.get("RAVEN_TEST_BINARY", ROOT / "bin/raven")).absolute()
TIMEOUT = 1800
WORKERS = max(1, min(2, int(os.environ.get("MISE_JOBS", "2"))))


def command(*args, env=None, cwd=ROOT, timeout=TIMEOUT):
    argv = [str(arg) for arg in args]
    with subprocess.Popen(argv, cwd=cwd, env=env or base_env(), text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, process_group=0) as child:
        try:
            out, err = child.communicate(timeout=timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            out, err = child.communicate()
            print(out + err, flush=True)
            raise
        return subprocess.CompletedProcess(argv, child.returncode, out, err)


def expect(result, exit_code, stdout="", stderr=""):
    print(f"exit {result.returncode} {' '.join(result.args)}\n{result.stdout}{result.stderr}", end="", flush=True)
    assert result.returncode == exit_code and stdout in result.stdout and stderr in result.stderr, result


MODELS = [
    ("specs/counter.qnt", 42),
    ("tests/veil/total.qnt", 61),
]


def positive(item, env):
    spec, states = item
    expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe", env=env),
           0, f"holds safe: veil, {states} states")


def tool_traps(scratch, *tools):
    trap = scratch / "traps"
    trap.mkdir()
    marker = scratch / "unexpected-launch"
    for tool in tools:
        executable = trap / tool
        executable.write_text(f"#!{sys.executable} -I\nfrom pathlib import Path\nPath({str(marker)!r}).touch()\nraise SystemExit(99)\n")
        executable.chmod(0o755)
    return trap, marker


def java_free_checks(scratch):
    scratch.mkdir()
    env, marker = trap_java(scratch, base_env())
    # Verify that Quint's Java-dependent backend reaches the trap itself.
    result = command(RAVEN, "quint", "verify", "specs/counter.qnt", "--invariant", "safe",
                     "--backend", "tlc", env=env)
    expect(result, 1, stderr="engine tlc")
    assert marker.exists(), "the TLC control did not start Java"
    marker.unlink()

    with ThreadPoolExecutor(WORKERS) as workers:
        list(workers.map(lambda item: positive(item, env), MODELS))
    expect(command("quint", "run", "tests/veil/total.qnt", "--backend", "rust", "--invariant", "safe",
                   "--max-steps", "61", "--max-samples", "5", "--seed", "42", env=env), 0, "[ok]")
    expect(command(RAVEN, "verify", "--starter", env=env), 0, "holds safe: veil, 42 states")

    project = scratch / "project"
    project.mkdir()
    write_spec(project / "m.qnt", """var n: int
action init = n' = 0
action step = n' = 1
invariant safe = n != 1
invariant fine = n >= 0""")
    (project / "raven.json").write_text(json.dumps({"version": 1, "models": {
        "m.qnt": {"verify": ["fine"], "refute": ["safe"]},
    }}))
    project_env = dict(env, RAVEN_VERIFY_FRESH="1", RAVEN_BUILD_ROOT=str(scratch / "builds"))
    expect(command(RAVEN, "verify", ".", cwd=project, env=project_env), 0,
           "raven verify: 3 passed, 0 failed, 0 blocked, 0 unresolved")
    assert not marker.exists(), "a migrated check started Java"


def explicit_veil_isolation(scratch):
    scratch.mkdir()
    trap, marker = tool_traps(scratch, "lake", "elan")
    foreign = scratch / "foreign-quint"
    foreign.mkdir()
    env = base_env({"QUINT_HOME": str(foreign), "HOME": str(scratch),
                    "XDG_CONFIG_HOME": str(scratch / "config"), "RAVEN_VEIL_HOME": str(veil_home()),
                    "PATH": str(trap) + os.pathsep + os.environ["PATH"],
                    "LAKE": str(trap / "lake"), "ELAN_HOME": str(scratch / "foreign-elan")})
    expect(command(RAVEN, "quint", "verify", "specs/counter.qnt", "--invariant", "safe",
                   "--backend", "veil", env=env), 0, "[ok]", "engine veil (--backend)")
    assert not marker.exists() and not any(foreign.iterdir())


def write_spec(path, body):
    path.write_text("module m {\n" + body + "\n}\n")
    return path.relative_to(ROOT)


def large_model(path, lines, upper_bound):
    # Each conjunct reaches the Lean elaborator. Only the counter affects the
    # state space, so its complete exploration still has four distinct states.
    body = ["var n: int", "action init = n' = 0",
            "action step = if (n < 3) n' = n + 1 else n' = n"]
    groups = 3 if lines > 460 else 1
    rows, remainder = divmod(lines - 6 - 2 * groups, groups)
    names = []
    for group in range(groups):
        name = f"rangeCheck{group}"
        names.append(name)
        body.append(f"val {name} = and {{")
        for i in range(1, rows + (group < remainder) + 1):
            body.append(f"    n >= -{i},")
        body.append("  }")
    body.append(f"val safe = and {{ {', '.join(names)}, n <= {upper_bound} }}")
    return write_spec(path, "\n".join(body))


def large_models(scratch):
    env = base_env({"QUINT_HOME": str(scratch / "quint"), "ELAN_HOME": str(scratch / "elan")})
    for bound, name, code, verdict in ((3, "large_safe", 0, "holds"), (2, "large_mutant", 1, "violated")):
        spec = large_model(scratch / f"{name}.qnt", 460, bound)
        assert len((ROOT / spec).read_text().splitlines()) == 460
        args = (RAVEN, "quint", "verify", spec, "--invariant", "safe")
        expect(command(*args, env=env), code, f"{verdict} safe: veil, 4 states")


PARTIAL = {
    "get": "Map(1 -> 2).get(n) == 2",
    "set": "Map(1 -> 2).set(n, 3) == Map(1 -> 3)",
    "setBy": "Map(1 -> 2).setBy(n, k => k + 1) == Map(1 -> 3)",
    "nth": "[1][n - 1] == 1",
    "replaceAt": "[1].replaceAt(n - 1, 2) == [2]",
    "head": "(if (n == 0) [] else [1]).head() == 1",
    "tail": "(if (n == 0) [] else [1]).tail() == []",
    "slice": "[1].slice(1, n) == []",
    "idiv": "1 / n == 1",
    "imod": "1 % n == 0",
    "ipow": "0 ^ n == 0",
    "assert": "assert(n != 0)",
}

# (extra declarations, invariant, undefined initializer, defined initializer).
PARTIAL_POSITIONS = {
    "literal_modulo": ("", "1 % {literal} == 0", 0, 1),
    "collection_input": ("", "Map(1 -> Set(2)).get(n).forall(k => k == k)", 0, 1),
    "select_input": ("", "Map(1 -> [2]).get(n).select(k => k == k) == [2]", 0, 1),
    "select_both": ("", "Map(1 -> [1]).get(n).select(k => 1 / k == 1) == [1]", 0, 1),
    "fold_collection_only": ("", "Map(1 -> Set(2)).get(n).fold(0, (a, k) => a + k) == 2", 0, 1),
    "fold_start_only": ("", "Set(2).fold(1 / n, (a, k) => a + k) == 3", 0, 1),
    "match_value_only": ("type C = A | B(int)", "match (Map(1 -> B(2)).get(n)) { | A => true | B(k) => k == 2 }", 0, 1),
    "or_first": ("", "or { 1 / n == 1, true }", 0, 1),
    "and_first": ("", "and { 1 / n == 1, true }", 0, 1),
    "literal_divisor": ("", "1 / {literal} == 1", 0, 1),
    "literal_exponent": ("", "0 ^ {literal} == 0", 0, 1),
    "implies_both": ("", "implies(1 / n == 5, 1 / (n + 1) == 1)", 0, 1),
    "implies_guard": ("", "implies(1 / n == 5, n == 0)", 0, 1),
    "if_guard": ("", "if (1 / n == 5) n >= 0 else n >= 0", 0, 1),
    "if_both": ("", "if (1 / n == 5) 1 / (n + 1) == 1 else n >= 0", 0, 1),
    "collection": ("", "(if (1 / n == 5) Set(1) else Set(1)).forall(k => 1 / k == 1)", 0, 1),
    "fold_inputs": ("", "(if (1 / n == 5) Set(1) else Set(1)).fold(2 / (n + 1), (a, k) => k / a) == 1", 0, 1),
    "fold_start": ("", "Set(1).fold(1 / n, (a, k) => 1 / k) == 1", 0, 1),
    "matched": ("type C = A | B(int)", "match (if (1 / n == 5) B(1) else B(1)) { | A => true | B(k) => 1 / k == 1 }", 0, 1),
    "named_argument": ("def divide(k: int): int = 1 / k\ndef invoke(f: int => int, k: int): int = f(k)",
                       "invoke(divide, n) == invoke(divide, n)", 0, 1),
    "setBy_inputs": ("", "Map(0 -> 1).setBy(if (1 / n == 5) 0 else 0, v => 2 / v) == Map(0 -> 2)", 0, 1),
    "partial_args": ("", "[5][if (1 / n == 5) 0 else 0] == 5", 0, 1),
}


def review_verdict(scratch, case):
    scratch.mkdir()
    spec = scratch / "m.qnt"
    base = "var n: int\naction init = n' = 0\naction step = n' = n\n"
    if case == "duplicate-map-keys":
        for keys, code in (("1, 1", 3), ("1, 2", 0)):
            first, second = keys.split(", ")
            # Inspect definedness of setToMap without a second partial operator.
            write_spec(spec, base + f"val safe = Set(({first}, 1), ({second}, 3)).setToMap().keys().contains(1)")
            expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe"), code,
                   "holds safe: veil" if code == 0 else "", "setToMap in safe")
    elif case == "refute-definition":
        write_spec(spec, """var n: int
var flag: bool
action init = all { n' = 0, flag' = false }
action step = all { n' = n, flag' = flag }
action never = all { n > 0, n' = n, flag' = flag }
val falseProperty = flag""")
        spec.write_text('module lib { val far = false }\n' +
                        spec.read_text().replace("module m {", "module m {\nimport lib.*", 1))
        for selectors in ((), ("--main", "m")):
            for name in ("never", "flag"):
                result = command(RAVEN, "quint", "refute", spec, name, *selectors)
                expect(result, 3, stderr="expected a named definition")
                assert not result.stdout
            for name in ("falseProperty", "far"):
                expect(command(RAVEN, "quint", "refute", spec, name, *selectors), 0,
                       f"violated {name}: simulator")
    elif case == "source-snapshot":
        quint = os.environ.get("RAVEN_TOOL_QUINT") or str(Path(subprocess.check_output(
            ["mise", "which", "quint"], text=True).strip()))
        for imported in (False, True):
            changed = scratch / "lib.qnt" if imported else spec
            if imported:
                write_spec(spec, 'import lib.* from "./lib"')
            old = base.replace("n' = n", "n' = if (n < 1) n + 1 else n") + "val safe = n == 0"
            new = old.replace("if (n < 1) n + 1 else n", "1 / n")
            prefix = "module lib" if imported else "module m"
            changed.write_text(prefix + " {\n" + old + "\n}")
            interposer = scratch / "quint"
            interposer.write_text(f"""#!{sys.executable} -I
import os, sys
from pathlib import Path
if sys.argv[1] == "verify":
    Path({str(changed)!r}).write_text({(prefix + " {\n" + new + "\n}")!r})
os.execv({quint!r}, [{quint!r}, *sys.argv[1:]])
""")
            interposer.chmod(0o755)
            expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe",
                           env=dict(base_env(), RAVEN_TOOL_QUINT=str(interposer))),
                   1, "violated safe: veil")
            assert new in changed.read_text()
    elif case == "imported-action-coverage":
        spec = scratch / "coverage.qnt"
        spec.write_bytes((ROOT / "formal/veil_testdata/coverage.qnt.txt").read_bytes())
        for args, diagnostic in (
            ((), "step does not assign extra"),
            (("--init", "incompleteInit", "--step", "completeStep"), "init does not assign extra"),
        ):
            expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe", *args), 3, stderr=diagnostic)
        expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe", "--step", "completeStep"), 0,
               "holds safe: veil, 4 states")
    elif case == "set-fold-order":
        write_spec(spec, """var n: int
action init = n' = 0
action step = n' = Set(1, 2, 3).fold(0, (a, k) => a * 10 + k)
val safe = n == 0 or n == 123""")
        expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe"), 0,
               "holds safe: veil, 2 states", "set fold uses Veil's iteration order")
        expect(command(RAVEN, "quint", "refute", spec, "safe"), 0, "violated safe: simulator")


def partial_position(scratch, name, case):
    declarations, expression, *initials = case
    for code, n in zip((3, 0), initials, strict=True):
        expr = expression.replace("{literal}", str(n))
        spec = write_spec(scratch / f"{name}_{n}.qnt", f"""{declarations}
var n: int
action init = n' = {n}
action step = n' = n
val safe = {expr}""")
        expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe"), code,
               "holds safe: veil" if code == 0 else "", "undefined value" if code == 3 else "")


def nondet_domains(scratch):
    for value in ("k", "[0][k]"):
        for n, code in ((0, 3), (1, 0)):
            name = "with_body" if value != "k" else "domain_only"
            spec = write_spec(scratch / f"{name}_{n}.qnt", f"""var n: int
action init = n' = {n}
action step = {{
  nondet k = (if (1 / n == 5) Set(0) else Set(0)).oneOf()
  n' = {value} + n
}}
val safe = n >= 0""")
            expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe"), code,
                   "holds safe: veil" if code == 0 else "", "undefined value" if code == 3 else "")


def partial_operator(scratch, name, expression):
    # Only this operator can make the run undefined. Test the same expression
    # against a valid input too, so an over-restrictive guard cannot pass.
    for n in (0, 1):
        body = f"var n: int\naction init = n' = {n}\naction step = n' = n\nval safe = {expression}"
        spec = write_spec(scratch / f"partial_{name}_{n}.qnt", body)
        result = command(RAVEN, "quint", "verify", spec, "--invariant", "safe")
        if n == 0:
            expect(result, 3, stderr=f"undefined value ({name} in safe)")
            assert not result.stdout
        else:
            expect(result, 0, "holds safe: veil, 1 state")


def partial_separate(scratch):
    with ThreadPoolExecutor(WORKERS) as workers:
        list(workers.map(lambda item: partial_operator(scratch, *item), PARTIAL.items()))
        list(workers.map(lambda item: partial_position(scratch, *item), PARTIAL_POSITIONS.items()))


def partial_messages(scratch):
    nondet_domains(scratch)
    base = "var n: int\naction init = n' = 0\naction step = n' = n\n"
    for expression in ("Set(2).map(i => i).chooseSome() == 1", "isFinite(Int)", "Set(1, 2).getOnlyElement() == 1"):
        spec = write_spec(scratch / "m.qnt", base + "val safe = " + expression)
        result = command(RAVEN, "quint", "verify", spec, "--invariant", "safe")
        expect(result, 3, stderr="no verdict")
        assert not result.stdout
    for init in ("all { false, n' = 0 }", "all { assert(false), n' = 0 }"):
        spec = write_spec(scratch / "m.qnt", f"var n: int\naction init = {init}\naction step = n' = n\nval safe = n == 0")
        expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe"), 3, stderr="no verdict")
    for expression in ("*", "true + 1 > 0", "unknown"):
        spec = write_spec(scratch / "m.qnt", base + "val safe = " + expression)
        for action, selectors in (("verify", ["--invariant", "safe"]), ("refute", ["safe"])):
            wrong = command(RAVEN, "quint", action, spec, *selectors)
            expect(wrong, 3, stderr="no verdict")
            assert not wrong.stdout and "m.qnt:" in wrong.stderr
    spec = write_spec(scratch / "m.qnt", base + "val safe = n == 0\nval other = n < 0")
    expect(command(RAVEN, "quint", "verify", spec, "--invariants", "safe", "other"),
           1, "violated other: veil, 1 state")


def reviewed_definedness(scratch):
    scratch.mkdir()
    base = "var n: int\naction init = n' = 0\naction step = n' = n\n"
    string_cases = [
        (r'"a\\b"', r'"a\b"', 3),
        (r'"a\b"', r'"a\b"', 0),
        ('"a\tb"', '"a\tb"', 0),
    ]
    for stored, queried, code in string_cases:
        spec = write_spec(scratch / "m.qnt", f"""var s: str -> int
action init = s' = Map({stored} -> 1)
action step = s' = s
val safe = s.get({queried}) != 1""" if code == 3 else f"""var s: str -> int
action init = s' = Map({stored} -> 1)
action step = s' = s
val safe = s.get({queried}) == 1""")
        result = command(RAVEN, "quint", "verify", spec, "--invariant", "safe")
        expect(result, code, stderr="get in safe")
    cases = [
        ("x' = 0", "all { x' = x, y' = 1 }", "", "init does not assign y"),
        ("all { x' = 0, y' = 0 }", "x' = 1 - x", "flip", "step does not assign y"),
        ("all { x' = 3, y' = twice }", "all { x' = x, y' = y }", "", "init reads x"),
        ("all { x' = l.length(), l' = [1] }", "all { x' = x, l' = l }", "", "init reads l"),
    ]
    for init, step, selector, diagnostic in cases:
        variables = "var x: int\nvar l: List[int]" if diagnostic.endswith(" l") else "var x: int\nvar y: int"
        spec = write_spec(scratch / "m.qnt", f"""{variables}
val twice = x + x
action init = {init}
action {selector or "step"} = {step}
val safe = x >= 0""")
        args = ["--step", selector] if selector else []
        result = command(RAVEN, "quint", "verify", spec, "--invariant", "safe", *args)
        expect(result, 3, stderr=diagnostic)
        assert not result.stdout
    spec = write_spec(scratch / "m.qnt", base + """
def app(f: int => int, x: int): int = f(x)
val safe = app(a => app(b => b + 1, a), n) > 0""")
    expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe"), 0, "holds safe: veil")
    spec = write_spec(scratch / "m.qnt", base.replace("step = n' = n", "step = n' = 1 / n") +
                      "val safe = n != 0")
    expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe"), 1, "violated safe: veil")
    spec = write_spec(scratch / "m.qnt", base.replace("step = n' = n", "step = n' = 1 / n") +
                      "val safe = 1 / n > 2")
    expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe"), 3, stderr="undefined value")
    action_guard = """var k: int
var x: int
var l: List[int]
var m: int -> int
action init = all { k' = 0, x' = 0, l' = [], m' = Map(0 -> 1) }
action guardA = all { m.keys().contains(k), l' = l }
action step = any {
  all { guardA, x' = m.get(k), k' = k, m' = m },
  all { k < 2, k' = k + 1, x' = x, l' = l, m' = m },
}
val safe = x <= 1"""
    spec = write_spec(scratch / "m.qnt", action_guard)
    expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe"), 3,
           stderr="move guards from guardA")
    for guard in ("all { m.keys().contains(k), k >= 0 }", "any { m.keys().contains(k), k < 0 }"):
        spec = write_spec(scratch / "m.qnt", action_guard.replace("all { guardA,", f"all {{ {guard}, l' = l,"))
        expect(command(RAVEN, "quint", "verify", spec, "--invariant", "safe"), 0, "holds safe: veil, 6 states")


def bounded_import(scratch):
    (scratch / "queue.qnt").write_text("""module queue {
  var xs: List[int]
  action init = xs' = []
  action step = {
    nondet v = Set(0, 1).oneOf()
    xs' = xs.append(v)
  }
  invariant safe = xs.length() <= 6
  val shorter = xs.length() < 6
}
""")
    spec = scratch / "queue_bounded.qnt"
    spec.write_text("""module queue_bounded {
  import queue.* from "./queue"
  var steps: int
  action init6 = all { init, steps' = 0 }
  action step6 = all { steps < 6, step, steps' = steps + 1 }
}
""")
    args = ["--init", "init6", "--step", "step6"]
    expect(command(RAVEN, "quint", "verify", spec.relative_to(ROOT), *args, "--invariant", "safe"),
           0, "holds safe: veil, 127 states")
    expect(command(RAVEN, "quint", "refute", spec.relative_to(ROOT), "shorter", *args),
           0, "violated shorter: simulator, 7 states")


@contextmanager
def plain_link(directory):
    """Veil refuses a home with a space in its path, and the checkout may have one."""
    with tempfile.TemporaryDirectory(prefix="raven-veil-home-", dir="/tmp") as alias:
        link = Path(alias) / "home"
        link.symlink_to(directory, target_is_directory=True)
        yield link


def checker_cache_and_isolation(scratch, source_root):
    root = scratch / "private-install"
    root.mkdir()
    with plain_link(root) as plain:
        checker_cache(scratch, source_root, root, plain)


def checker_cache(scratch, source_root, root, plain):
    # The damage and cleanup tests operate on an owned filesystem clone.
    old_home, = (p for p in source_root.glob("quint-0.35.0-*") if p.is_dir())
    home = root / old_home.name
    clone = ["cp", "-cR"] if sys.platform == "darwin" else ["cp", "--reflink=auto", "-a"]
    expect(command(*clone, old_home, home), 0)
    (root / f"{home.name}.lock").touch()
    workspace, = (home / "veil").glob("workspace-*")
    binaries = workspace / ".lake/quint_checkers"
    library = workspace / "Quint/Builtins.lean"
    digest = hashlib.sha256(library.read_bytes()).digest()
    trap, marker = tool_traps(scratch, "lake", "elan", "java")
    env = base_env({"RAVEN_VEIL_HOME": str(plain), "QUINT_HOME": str(plain / home.name),
                    "PATH": str(trap)+os.pathsep+os.environ["PATH"], "LAKE": str(trap/"lake"),
                    "ELAN_HOME": str(trap), "LEAN_PATH": str(trap)})
    lean_before = command("lean", "--version").stdout
    expect(command(RAVEN, "veil", "clean", env=env), 0, "removed Veil checkers")
    installed = set()
    checks = []
    for initial in range(142, 148):
        spec = write_spec(scratch / f"cache_{initial}.qnt",
                          f"var a: int\naction init = a' = {initial}\naction step = a' = a\nval safe = a > 0")
        argv = [RAVEN, "quint", "verify", spec, "--invariant", "safe"]
        start = time.monotonic()
        expect(command(*argv, env=env), 0, "holds safe: veil, 1 state")
        print(f"Initial cache check {spec.name} took {time.monotonic()-start:.2f}s", flush=True)
        current = set(binaries.iterdir())
        assert installed <= current, f"Quint evicted {installed - current}"
        checker_dir, = current - installed
        installed = current
        checker = checker_dir / "checker"
        checks.append((argv, checker, checker.stat().st_mtime_ns))
        # Pass Quint's 60-second grace period without sleeping. Preserve the
        # relative date so only Raven's hold keeps the directory in the future.
        info = checker_dir.stat()
        os.utime(checker_dir, ns=(info.st_atime_ns, info.st_mtime_ns - 120_000_000_000))
    assert len(installed) == 6
    for argv, checker, mtime in checks:
        start = time.monotonic()
        expect(command(*argv, env=env), 0, "holds safe: veil, 1 state")
        print(f"Repeated cache check {argv[3].name} took {time.monotonic()-start:.2f}s", flush=True)
        assert set(binaries.iterdir()) == installed and checker.stat().st_mtime_ns == mtime
    argv, checker, _ = checks[0]
    checker.write_bytes(b"")
    damaged = command(*argv, env=env)
    expect(damaged, 3, stderr="no verdict")
    assert not damaged.stdout
    expect(command(RAVEN, "veil", "clean", env=env), 0, "removed Veil checkers")
    assert not any(binaries.iterdir())
    expect(command(*argv, env=env), 0, "holds safe: veil, 1 state")
    assert not marker.exists()
    assert hashlib.sha256(library.read_bytes()).digest() == digest
    assert command("lean", "--version").stdout == lean_before


def install_only():
    with tempfile.TemporaryDirectory(prefix="veil-fresh-", dir=ROOT / ".raven") as scratch:
        with plain_link(scratch) as plain:
            env = base_env({"RAVEN_VEIL_HOME": str(plain)})
            expect(command(RAVEN, "veil", "install", env=env, timeout=3600), 0, "ready ")
            expect(command(RAVEN, "veil", "install", "--check", env=env), 0, "ready ")


def partial_checks(area):
    import veil_shared

    sys.path.insert(0, str(ROOT / "scripts"))
    from check_modes import controls

    requested = controls()
    veil_shared.run(area, PARTIAL, PARTIAL_POSITIONS, command, RAVEN, expect, WORKERS,
                    control=requested)
    if requested:
        partial_separate(area)
    partial_messages(area)


def main():
    def timed(group, check, *args):
        start = time.monotonic()
        try:
            check(*args)
        finally:
            print(f"{group}: {time.monotonic() - start:.1f} s", flush=True)

    if len(sys.argv) == 4 and sys.argv[1] == "model":
        model, count = sys.argv[2:]
        with Harness("veil-model") as harness:
            verify_state_count(harness, [str(RAVEN), "quint", "verify", model, "--invariant", "safe"], model, ["safe"], int(count))
        return
    if sys.argv[1:] == ["install"]:
        timed("install", install_only)
        return
    with tempfile.TemporaryDirectory(prefix="veil-real-", dir=ROOT / ".raven") as scratch:
        area = Path(scratch)
        review_cases = ("duplicate-map-keys", "refute-definition", "source-snapshot",
                        "imported-action-coverage", "set-fold-order")
        groups = {
            "java-free": (java_free_checks, area / "java-free"),
            "explicit-isolation": (explicit_veil_isolation, area / "explicit-veil"),
            "large": (large_models, area),
            "reviewed-definedness": (reviewed_definedness, area / "definedness"),
            **{case: (review_verdict, area / case, case) for case in review_cases},
            "partial": (partial_checks, area),
            "partial-separate": (partial_separate, area),
            "bounded-import": (bounded_import, area),
        }
        regular = ("java-free", "explicit-isolation", "large", "reviewed-definedness", *review_cases)
        selected = sys.argv[1:]
        if not selected:
            selected = (*regular, "partial", "bounded-import", "checker-cache")
        elif selected == ["regular"]:
            selected = (*regular, "bounded-import")
        elif selected != ["checker-cache"] and not all(group in groups for group in selected):
            raise SystemExit(f"unknown Veil groups: {' '.join(selected)}")
        for group in selected:
            if group == "checker-cache":
                timed(group, checker_cache_and_isolation, area, Path(veil_home()))
            else:
                timed(group, *groups[group])


if __name__ == "__main__":
    main()
