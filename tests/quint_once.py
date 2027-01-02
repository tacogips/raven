"""Launch counts, conservative fallback, per-part reuse and Quint compatibility."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import tomllib
import traceback

from verify_reuse import (Lab as ReuseLab, ROOT, RAVEN, command, model, mutation_tree,
                          native_build, real_tool, replace, require, shown, write)
from fault_controls import Anchor, gate
from veil_fixture import fake_home

PIN = tomllib.loads((ROOT / "mise.toml").read_text())["tools"]["github:quint-co/quint"]["version"]
NAMES = ("a", "b", "c", "d", "e")
MEMORY = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
FAKE = r'''
import json, os, re, signal, sys
from pathlib import Path
case = json.loads(Path(CONTROL).read_text())
argv = sys.argv[1:]
verb = argv[0]
with open(LOG, "a") as log:
    log.write(json.dumps(argv) + "\n")

def option(name):
    return argv[argv.index(name) + 1]

def options(name):
    rest = argv[argv.index(name) + 1:]
    return rest[:next((i for i, arg in enumerate(rest) if arg.startswith("--")), len(rest))]

def write_out(data):
    Path(option("--out")).write_text(json.dumps(data))

if verb == "--version":
    print(case.get("version", PIN))
elif verb == "veil":
    assert argv == ["veil", "status"], argv
elif verb == "typecheck" and "--out" not in argv:
    if case.get("type_error"):
        print("TYPECHECK: bad operation")
        sys.exit(9)
elif verb == "compile":
    record = json.loads(Path(FIXTURE).read_text())
    name = option("--invariant")
    declarations = record["modules"][0]["declarations"]
    declarations[2]["name"] = name
    declarations[-1]["expr"]["args"][0]["name"] = name
    record["invariants"] = [name]
    write_out(record)
elif verb == "typecheck":
    if case.get("type_error"):
        sys.exit(9)
    compiled = Path(option("--out")).with_name("compiled.json")
    if not compiled.exists():
        sys.exit(0)
    record = json.loads(compiled.read_text())
    for module in record["modules"]:
        module["declarations"] = [d for d in module["declarations"] if not d.get("name", "").startswith("q::")]
    write_out(record)
elif verb == "verify":
    write_out({"status": "ok", "exploredStates": 4})
elif verb == "run" and "--witnesses" in argv:
    samples = int(option("--max-samples"))
    rows = []
    for name in options("--witnesses"):
        count = 0 if name[4:-1] in case.get("miss", []) else 1
        rows.append(f"{name} was observed in {count} trace(s) out of {samples} explored (1.00%)")
    fault = case.get("report")
    if fault == "missing":
        rows.pop()
    if fault == "double":
        rows.append(rows[-1])
    if fault == "total":
        rows[0] = rows[0].replace(f"out of {samples}", "out of 999")
    if fault == "count":
        rows[0] = rows[0].replace("in 1 ", f"in {samples + 1} ")
    if fault == "color":
        rows[0] = "\x1b[32m" + rows[0]
    print("\n".join(rows), flush=True)
    if fault == "signal":
        os.kill(os.getpid(), signal.SIGTERM)
    sys.exit(1 if fault == "exit" else 0)
elif verb == "run" and "--out" in argv:
    name = option("--invariant")
    if name in case.get("inconclusive", []):
        sys.exit(7)
    if name in case.get("miss", []):
        write_out({"status": "ok"})
        sys.exit(0)
    write_out({"status": "violation", "trace": [{"kind": "app", "opcode": "Rec", "args": [
        {"kind": "str", "value": "x"}, {"kind": "int", "value": 7}]}],
        "modules": [{"name": "m", "declarations": [{"kind": "def", "name": name,
            "qualifier": "val", "expr": {"kind": "bool", "value": False}}]}]})
    sys.exit(1)
elif verb in ("run", "test") and Path(argv[1]).name == "m.qnt":
    names = options("--invariants") if "--invariants" in argv else [option("--invariant")] if verb == "run" else []
    if verb == "test" and case.get("directed_fail") == option("--match"):
        print("DIRECTED: bad operation")
        sys.exit(8)
    if case.get("run_fail") or case.get("type_error") or any(n in case.get("violated", []) for n in names):
        print("SIMULATION: bad operation")
        sys.exit(8)
    if "--out-itf" in argv:
        pattern = option("--out-itf")
        ids = ["one"] if verb == "test" else range(max(0, int(option("--n-traces"))-int(case.get("short_trace", 0))))
        for i in ids:
            Path(pattern.replace("{seq}", str(i)).replace("{test}", str(i))).write_text('{"vars":["x"],"states":[{"x":0}]}')
'''


class Lab(ReuseLab):
    def __init__(self, area, binary=RAVEN):
        super().__init__(area, binary)
        self.case = area / "case.json"
        self.starts = area / "starts.log"
        self.install = area / "veil"
        self.installed = fake_home(self.install, {})
        workspace = self.installed / "veil/workspace-0123456789abcdef"
        (workspace / "Quint").mkdir()
        for leaf in ("lake-manifest.json", "lean-toolchain", "Quint.lean"):
            write(workspace / leaf, "fixture")
        self.home = area / "home"
        self.home.mkdir()
        self.env.update(HOME=str(self.home), XDG_CONFIG_HOME=str(self.home / "config"),
                        RAVEN_VEIL_HOME=str(self.install), RAVEN_KEEP_TEST_SCRATCH="1")
        if sys.platform == "darwin" and " " in str(self.install):
            stat = self.install.stat()
            self.env["RAVEN_VEIL_HOME"] = f"/.vol/{stat.st_dev}/{stat.st_ino}"
        evaluator = Path(self.env["QUINT_HOME"])
        shutil.copytree(evaluator, self.installed, dirs_exist_ok=True)
        tool = Path(self.env["RAVEN_TOOL_QUINT"])
        constants = dict(CONTROL=str(self.case), LOG=str(self.starts), PIN=PIN,
                         FIXTURE=str(ROOT / "formal/veil_fixture.json"))
        write(tool, f"#!{sys.executable} -I\n" + "\n".join(f"{k} = {v!r}" for k, v in constants.items()) + "\n" + FAKE)
        self.spec = self.project / "m.qnt"
        self.source()
        self.set()

    def source(self, extra=""):
        write(self.spec, model("m", extra + "  action other = x' = 0\n" +
                               "".join(f"  val {name} = x != 0\n" for name in NAMES)))

    def set(self, **case):
        write(self.case, json.dumps(case))
        self.clear()

    def clear(self):
        write(self.starts, "")

    def models(self, cfg):
        self.config(lambda data: data.update(models={"m.qnt": cfg}))

    def call(self, *args, code=0):
        return command([self.binary, *args], self.project, self.env, self.directory, code)

    def calls(self, *, warm=False):
        rows = [json.loads(row) for row in self.starts.read_text().splitlines()]
        return [row for row in rows if row != ["--version"] and (warm or Path(row[1]).name != "warm.qnt")]

    def searches(self):
        return [row for row in self.calls() if row[0] == "run" and "--out" in row]

    def witnesses(self):
        return [row for row in self.calls() if "--witnesses" in row]

    def log_texts(self, kind):
        last = max(self.output.glob("verify.*"), key=lambda p: p.stat().st_mtime_ns)
        return [(p / "log.txt").read_text() for p in sorted(last.glob(f"*-{kind}")) if (p / "log.txt").exists()]


def option(argv, flag):
    return argv[argv.index(flag) + 1]


def check(condition, diagnostic, lab):
    require(condition, f"{diagnostic}: {lab.calls()!r} ({lab.directory})")


def t1(lab):
    lab.models({"refute": list(NAMES[:4])})
    first = lab.run()
    check(len(lab.witnesses()) == 1 and len(lab.calls()) == 3 and not lab.searches(), "T1: launches", lab)
    check("5 ran, 0 reused" in first.stdout, "T1: separate passes", lab)
    lab.clear()
    again = lab.run()
    check(not lab.calls(warm=True) and "0 ran, 5 reused" in again.stdout, "T1: cache hit", lab)
    lab.models({"refute": list(NAMES)})
    lab.clear()
    added = lab.run()
    check(not lab.witnesses() and len(lab.searches()) == 1 and "1 ran, 5 reused" in added.stdout, "T1: one member added", lab)


def t2(lab):
    lab.models({"refute": list(NAMES[:4])})
    lab.set(miss=["d"])
    result = lab.run(code=None)
    searches = lab.searches()
    check(result.returncode == 1 and len(searches) == 1 and option(searches[0], "--invariant") == "d" and
          option(searches[0], "--max-samples") == "20000" and
          any(row[0] == "verify" for row in lab.calls()), "T2: full single fallback", lab)


def t3(lab):
    before = {}
    for name in NAMES[:4]:
        lab.models({"refute": [name]})
        lab.run("--fresh")
        before[name], = lab.log_texts("refute")
    lab.models({"refute": list(NAMES[:4])})
    for fault in ("exit", "signal", "missing", "double", "total", "count", "color"):
        lab.set(report=fault)
        result = lab.run("--fresh")
        logs = lab.log_texts("refute")
        check(len(lab.witnesses()) == 1 and len(lab.searches()) == 4 and
              logs == list(before.values()) and result.stdout.count("ok      refute") == 4,
              f"T3: {fault} must repeat every member with the single log", lab)


def t4(lab):
    lab.source('  import dep.* from "./dep"\n')
    dep = lab.project / "dep.qnt"
    write(dep, "module dep { val imported = false }")
    lab.models([{"refute": ["a", "b", "imported"], "verify": ["safe"]}, {"init": "other", "refute": ["c"]}])
    lab.run("--fresh")
    witness, = lab.witnesses()
    check([arg for arg in witness if arg.startswith("not(")] == ["not(a)", "not(b)"] and
          {option(row, "--invariant") for row in lab.searches()} == {"imported", "c"},
          "T4: imported names, other init and check stay separate", lab)
    write(dep, "module dep { val imported = false\n val infinite = Int }")
    lab.clear()
    lab.run("--fresh")
    check(not lab.witnesses() and len(lab.searches()) == 4, "T4: Int in a transitive source", lab)


def verbs(lab):
    return [row[0] for row in lab.calls() if Path(row[1]).name == "m.qnt"]


def t5(lab):
    lab.models({})
    for case, expected, code, final in (
        ({}, ["typecheck", "run"], 0, ""),
        ({"run_fail": True}, ["typecheck", "run"], 1, "SIMULATION: bad operation"),
        ({"type_error": True}, ["typecheck", "typecheck"], 1, "TYPECHECK: bad operation"),
    ):
        lab.set(**case)
        result = lab.run("--fresh", code=None)
        check(result.returncode == code and verbs(lab) == expected, f"T5: {case} repeats full steps", lab)
        text, = lab.log_texts("model")
        if final:
            check(text.startswith("$ ") and " quint check m.qnt --main m --init init --step step --found " in text.splitlines()[0] and
                  text.count(final) == 1 and (not case.get("type_error") or "SIMULATION" not in text),
                  f"T5: {case} preserves original failure log", lab)
    lab.config(lambda cfg: cfg.update(replays={"r": {"models": ["m.qnt"], "inputs": []}}))
    write(lab.project / "r/main.odin", 'package main\nimport q "../quint-odin"\nmain :: proc() {}\n')
    write(lab.project / "quint-odin/q.odin", "package quint_odin\n")
    lab.models({"traces": 2})
    lab.set(short_trace=1)
    lab.run("--fresh", code=1)
    text, = lab.log_texts("model")
    check(verbs(lab) == ["typecheck", "run"] and text.count("Incomplete trace set: found 1, expected 2") == 1,
          "T5: incomplete trace set fails once", lab)

    lab.config(lambda cfg: cfg.pop("replays"))
    (lab.project / "r/main.odin").unlink()
    lab.source("  run one = init\n  run two = init\n")
    lab.models([{"invariant": "a", "runs": "^one$"}, {"invariant": "b", "runs": "^two$"}])
    lab.set(directed_fail="^two$")
    lab.run("--fresh", code=1)
    steps = lab.calls()
    simulations = [row for row in steps if row[0] == "run"]
    check(sum(row[0] == "typecheck" for row in steps) == 2 and
          len(simulations) == 2 and "--invariants" in simulations[0] and
          option(simulations[1], "--invariant") == "b" and
          sum(row[0] == "test" and option(row, "--match") == "^two$" for row in steps) == 2,
          "T5: a grouped member with failed directed runs repeats all its steps", lab)


def t6(lab):
    lab.source("  run one = init\n")
    lab.models([{"invariant": "a"}, {"invariant": "b"}, {"invariant": "a", "runs": "^one$"}])
    lab.run("--fresh")
    simulations = [row for row in lab.calls() if row[0] == "run"]
    check(len(simulations) == 1 and simulations[0][simulations[0].index("--invariants")+1:][:2] == ["a", "b"] and
          verbs(lab).count("test") == 3, "T6: combined invariants with directed runs", lab)
    lab.set(violated=["b"])
    failed = lab.run("--fresh", code=1)
    check(len([row for row in lab.calls() if row[0] == "run"]) == 4 and
          failed.stdout.count("FAIL    model") == 1, "T6: group failure checks each configuration", lab)
    lab.set()
    # A configured replay takes the first model's traces. The other two still group.
    lab.config(lambda cfg: cfg.update(replays={"r": {"models": ["m.qnt"], "inputs": []}}))
    write(lab.project / "r/main.odin", 'package main\nimport q "../quint-odin"\nmain :: proc() {}\n')
    write(lab.project / "quint-odin/q.odin", "package quint_odin\n")
    lab.models([{"invariant": "a", "traces": 2}, {"invariant": "b"}, {"invariant": "a", "runs": "^one$"}])
    lab.run("--fresh")
    simulations = [row for row in lab.calls() if row[0] == "run"]
    check(len(simulations) == 2 and sum("--out-itf" in row for row in simulations) == 1 and
          sum("--invariants" in row for row in simulations) == 1, "T6: replay has its own run", lab)


def t7(lab):
    lab.set(miss=["c", "d"], inconclusive=["d"])
    result = lab.call("quint", "refute", "m.qnt", "b", "c", "d", "a", "--main", "m", code=1)
    check(re.findall(r"^violated (\w+):", result.stdout, re.M) == ["b", "a"] and
          "holds c:" in result.stdout and "no verdict:" in result.stderr, "T7: first bad exit and ordered results", lab)
    for names in (["a", "a"], ["a", "1b"], ["a", "other.qnt"]):
        lab.clear()
        lab.call("quint", "refute", "m.qnt", *names, code=2)
        check(not lab.starts.read_text(), "T7: bad operands start no tool", lab)
    lab.clear()
    result = lab.call("quint", "refute", "m.qnt", "a", "--main", "m")
    check(result.stdout == "[State 0]\nx = 7\nviolated a: simulator, 1 state, seed 42\n" and
          [row[0] for row in lab.calls()] == ["run"], "T7: single name output and starts", lab)


def t10(lab):
    lab.source('  import e.* from "./specs/e"\n')
    odin = lab.project / "e/e.odin"
    write(odin, "package e\n")
    write(lab.project / "specs/e.qnt", "// raven-ir extract-quint (raven-ir/1 quint)\n// source: e\n" + model("e"))

    def cycle(one, two, verb):
        lab.models(one)
        lab.run()
        lab.models(two)
        lab.clear()
        result = lab.run()
        check("1 ran," in result.stdout and "reused  extraction specs/e.qnt" in result.stdout and
              not lab.witnesses() and len([row for row in lab.calls() if row[0] == verb and
                                          Path(row[1]).name == "m.qnt"]) == 1, "T10: one new member only", lab)
        if verb == "run":
            check(all("--invariants" not in row for row in lab.calls()), "T10: a single new configuration", lab)
        lab.models(one)
        lab.clear()
        result = lab.run()
        check("0 ran," in result.stdout and not lab.calls(warm=True), "T10: removal keeps the old member", lab)

    cycle({"refute": ["a"]}, {"refute": ["a", "b"]}, "run")
    cycle({"refute": ["a"]}, [{"refute": ["a"]}, {"invariant": "b"}], "run")
    write(odin, "package e\n// changed\n")
    result = lab.run("--list", code=None)
    check(sum("part extraction specs/e.qnt" in line for line in result.stdout.splitlines()
              if "would run" in line and ("refute m.qnt" in line or "model m.qnt" in line)) == 2,
          "T10: describe the changed non-tool dependency", lab)


def t8(lab):
    # A 0.35.0 workspace is still recognised as a directory that belongs to
    # its original toolchain. Verification must leave every byte intact.
    original = lab.installed.with_name(lab.installed.name.replace(PIN, "0.35.0"))
    lab.installed.rename(original)
    before = {p.relative_to(original): p.read_bytes() for p in original.rglob("*") if p.is_file()}
    result = lab.call("quint", "verify", "m.qnt", "--invariant", "safe", code=3)
    check("Veil is not installed; run: raven veil install" in result.stderr and
          {p.relative_to(original): p.read_bytes() for p in original.rglob("*") if p.is_file()} == before,
          "T8: old installation is refused intact", lab)
    original.rename(lab.installed)
    lab.set(version="0.35.0")
    result = lab.call("quint", "refute", "m.qnt", "a", code=3)
    check(f'Veil requires Quint {PIN} (found "0.35.0")' in result.stderr and not lab.calls(),
          "T8: old executable is refused", lab)
    lab.set()
    lab.models({"refute": ["a"]})
    lab.run()
    lab.set(version="0.35.0")
    listing = lab.run("--list", code=None)
    check("would run    model m.qnt" in listing.stdout and "would run    refute m.qnt" in listing.stdout and
          "version of Quint" in listing.stdout, "T8: old parts miss the version key", lab)
    result = lab.run(code=1)
    check("2 ran, 0 reused" in result.stdout, "T8: parts were retried", lab)


def t9(directory):
    directory.mkdir()
    tool = real_tool("quint")
    home = directory / "home"
    home.mkdir()
    veil = directory / "veil"
    veil.mkdir()
    alias = str(veil)
    if sys.platform == "darwin" and " " in alias:
        stat = veil.stat()
        alias = f"/.vol/{stat.st_dev}/{stat.st_ino}"
    env = dict(os.environ, HOME=str(home), XDG_CONFIG_HOME=str(home / "config"),
               QUINT_HOME=os.environ.get("QUINT_HOME") or str(Path.home() / ".quint"),
               RAVEN_VEIL_HOME=alias, RAVEN_BUILD_ROOT=str(directory / "builds"), RAVEN_TOOL_QUINT=tool)
    spec = directory / "rare.qnt"
    write(spec, """module rare {
  var x: int
  action init = { nondet sample = 0.to(20).oneOf()
                  x' = sample }
  action step = x' = x
  val a = x != 0
  val b = x != 20
}
""")
    args = [RAVEN, "quint", "refute", spec, "a", "b", "--main", "rare", "--sim-steps", "2"]
    result = command(args, directory, env, directory)
    require(re.findall(r"^violated (\w+): simulator, reached", result.stdout, re.M) == ["a", "b"], shown(result))
    for name in ("a", "b"):
        result = command([RAVEN, "quint", "refute", spec, name, "--main", "rare", "--sim-steps", "2"], directory, env, directory)
        require(f"violated {name}: simulator," in result.stdout, shown(result))
    for names, code in ((["a"], 1), (["b"], 1), (["a", "b"], 1)):
        flag = "--invariants" if len(names) > 1 else "--invariant"
        command([tool, "run", spec, "--backend", "rust", "--seed", "42", "--max-samples", "1000",
                 "--max-steps", "2", flag, *names], directory, env, directory, code)
    broken = directory / "broken.qnt"
    write(broken, """module broken {
  var x: int
  action init = x' = 0
  action step = x' = x + 1
  val a = x != 1
  val b = x != 1 / x
}
""")
    result = command([RAVEN, "quint", "refute", broken, "a", "b", "--main", "broken", "--sim-steps", "2"],
                     directory, env, directory, 3)
    require("violated a: simulator," in result.stdout and "common search decided nothing" in result.stderr, shown(result))
    for name, phrase, diagnostic in (
        ("invalid_type", 'val bad = 1 + "a"', "Couldn't unify int and str"),
        ("invalid_effect", "val bad = x' = 1", "val operators may only read state variables"),
        ("invalid_mode", "pure val bad = x", "pure val operators may not interact with state variables"),
    ):
        invalid = directory / f"{name}.qnt"
        write(invalid, model(name, f"  {phrase}\n  run one = init\n"))
        for args in (["run", "--invariant", "safe", "--max-samples", "1"], ["test", "--match", "^one$"]):
            verb, *options = args
            refused = command([tool, verb, invalid, "--backend", "rust", "--seed", "42", *options],
                              directory, env, directory, 1)
            require(diagnostic in refused.stderr + refused.stdout and "typechecking failed" in refused.stderr,
                    shown(refused))


CASES = (t1, t2, t3, t4, t5, t6, t7, t8, t10)

CONTROLS = {
    "C1": ("cli/refute_together.odin", "if witness.traces > 0 {", "if witness.traces >= 0 {", t2),
    "C2": ("cli/refute_together.odin", "if code != 0 || close_err != nil {", "if close_err != nil {", t3),
    "C3": ("cli/verify_run_posix.odin", "if !ended || result == 0 || !p.short {", "if !ended || result == 0 || !p.short || previous != 0 {", t5),
    "C4": ("formal/together.odin", 'is_word(t, "Int") || is_word(t, "Nat")', 'is_word(t, "Nat")', t4),
    "C5": ("formal/together_model.odin", 'if typechecked == "" {return root, ""}',
           'if typechecked == "" || root != nil {return root, ""}', "together_model"),
    "C6": ("formal/together.odin", "if (x.seed if x.seed != 0 else default_seed) != (y.seed if y.seed != 0 else default_seed)",
           "if default_seed == 0", "together_discovery"),
    "C7": ("cli/verify_reuse.odin", "if state.plan.parts[need].kind == .Tool {continue}",
           "if state.plan.parts[need].kind == .Tool {non_tool += 1; continue}", t10),
}


def fault(directory, name):
    path, old, new, case = CONTROLS[name]
    odin = real_tool("odin")
    unit = isinstance(case, str)
    packages = ("formal",) if unit else ("cli", "ir", "support", "formal", "reuse", "quint-odin", "lean-odin", "tests/parity_native/spec")
    tree = mutation_tree(directory, name, packages)
    replace(tree / path, old, new)
    if unit:
        binary = directory / (name + "-unit")
        command([odin, "check", tree / "formal", "-vet", "-no-entry-point", MEMORY], ROOT, None, directory)
        command([odin, "build", tree / "formal", "-build-mode:test", "-o:none", MEMORY, f"-out:{binary}"],
                ROOT, None, directory)
        result = command([binary, f"-tests:{case}"], ROOT, None, directory, 1)
        require(f"formal.{case}" in result.stdout + result.stderr, shown(result))
    else:
        binary = native_build(directory, odin, tree / "cli", name + "-raven")
        lab = Lab(directory / (name + "-fixture"), binary)
        try:
            case(lab)
        except Exception as err:
            # The expected product/launch assertion or verdict must reject the mutant.
            require(f"{case.__name__.upper()}:" in str(err),
                    f"{name} failed for another reason: {err}")
        else:
            raise AssertionError(name + " survived")
    print(name, "rejected", flush=True)


def main():
    base = (ROOT / ".raven").resolve()
    directory = Path(tempfile.mkdtemp(prefix="quint-once.", dir=base)).resolve()
    print("quint-once evidence:", directory, flush=True)
    cases = {test.__name__: test for test in CASES + (t9,)}
    chosen = [cases[name] for name in sys.argv[1:]] if sys.argv[1:] else cases.values()

    def one(test):
        area = directory / test.__name__
        test(area if test == t9 else Lab(area))
        print(test.__name__, "passed", flush=True)

    errors = []
    with ThreadPoolExecutor(max_workers=3) as pool:
        pending = [pool.submit(one, test) for test in chosen]
        for future in pending:
            try:
                future.result()
            except Exception:
                errors.append(traceback.format_exc())
    if errors:
        raise AssertionError("\n".join(errors))

    def mutants():
        with ThreadPoolExecutor(max_workers=3) as pool:
            list(pool.map(lambda name: fault(directory, name), CONTROLS))

    anchors = [Anchor(name, path, old) for name, (path, old, _, _) in CONTROLS.items()]
    if not sys.argv[1:]:
        gate("test:quint-once", len(cases), anchors, mutants, root=ROOT)


if __name__ == "__main__":
    main()
