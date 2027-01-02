"""Acceptance and source controls for the shared test and formal owner commands."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from build_reuse import MEMORY, ODIN, Project, QUINT, WRAPPER, wait_for
from verify_reuse import (RAVEN, ROOT, command, model, native_build, real_tool,
                          replace, require, shown, write)
from fault_controls import Anchor, gate
from init_run import Failed


TIMEOUT = 1800
FLAGS = ("-vet", "-o:none", MEMORY)
INLINE = "-define:ODIN_TEST_INLINE=true"
DONE = "the test program ended before its selected tests finished"
TEST_SOURCE = r'''
package PKG
import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:testing"
import "core:time"
MODE :: #config(MODE, 1)
VALUE :: "original"
@(test)
good :: proc(t: ^testing.T) {fmt.printfln("selected PKG %s %d", VALUE, MODE)}
@(test)
good_more :: proc(t: ^testing.T) {fmt.println("selected more PKG")}
'''
FAULTS = r'''
@(test)
a_quits :: proc(t: ^testing.T) {os.exit(0)}
@(test)
b_two :: proc(t: ^testing.T) {
    testing.expect(t, os.write_entire_file("unexpected", "ran") == nil)
}
@(test)
crash :: proc(t: ^testing.T) {posix.kill(posix.getpid(), .SIGKILL)}
@(test)
leak :: proc(t: ^testing.T) {
    data, err := new(int, context.allocator)
    if !testing.expect(t, err == nil) {return}
    data^ = 1
}
@(test)
failed :: proc(t: ^testing.T) {testing.expect(t, false, "deliberate test failure")}
@(test)
hold :: proc(t: ^testing.T) {
    testing.expect(t, os.write_entire_file("test-pid", fmt.aprintf("%d", os.get_pid(), allocator = context.temp_allocator)) == nil)
    for !os.exists("leave") {time.sleep(20*time.Millisecond)}
}
'''


class Shared(Project):
    def __init__(self, directory, binary=RAVEN, faults=False):
        # Reuse the instrumented compiler and process/log helpers. This fixture needs no C library.
        self.directory = directory
        self.project = directory / "project with spaces"
        self.project.mkdir(parents=True)
        self.binary = binary
        self.log = directory / "compiler.jsonl"
        self.wrapper = directory / "odin"
        wrapper = WRAPPER.replace('if (control / "fail").exists():',
                                  'if (control / "fail").exists() or (control / f"fail.{os.getpid()}").exists():')
        self.wrapper_text = f"#!{sys.executable}\nODIN = {ODIN!r}\nCONTROL = {str(directory)!r}\n" + wrapper
        write(self.wrapper, self.wrapper_text)
        self.wrapper.chmod(0o700)
        self.env = fixture_env(directory) | {"RAVEN_TOOL_ODIN": str(self.wrapper)}
        packages = ("pa", "pb", "pc")
        for name in packages:
            source = TEST_SOURCE.replace("PKG", name)
            if name == "pa" and faults:
                source += FAULTS
            elif not faults or name != "pa":
                source = source.replace('import "core:os"\nimport "core:sys/posix"\n', "").replace('import "core:time"\n', "")
            write(self.project / f"odin/{name}/test.odin", source)
        self.config = {"version": 1, "tests": {"roots": ["odin"], "programs": {
            "threaded": {"flags": list(FLAGS)}, "inline": {"flags": [*FLAGS, INLINE]}}}}
        self.save()
        self.call(["git", "init", "-q"])
        self.call(["git", "add", "."])
        for name in packages:
            self.call([ODIN, "check", f"odin/{name}", "-vet", "-no-entry-point"])

    def save(self):
        write(self.project / "raven.json", json.dumps(self.config))

    def prepare(self, program="threaded", env=None, code=0):
        return self.call([self.binary, "builds", "tests", program], env, code)

    def args(self, kind="test", path="pa", flags=(), args=None):
        return [self.binary, "builds", "odin", kind, f"odin/{path}", *FLAGS, *flags,
                *(( "--", *args) if args is not None else ())]

    def run(self, path="pa", flags=(), args=("-tests:pa.good",), env=None, code=0):
        return self.call(self.args(path=path, flags=flags, args=args), env, code)

    def compiled(self, count, **kwargs):
        before = self.count()
        result = self.run(**kwargs)
        require(self.count() - before == count, f"expected {count} request compilations\n{shown(result)}")
        return result


def fixture_env(directory):
    return {k: v for k, v in os.environ.items() if not k.startswith(("ODIN_", "RAVEN_"))} | {
        "RAVEN_BUILD_ROOT": str(directory / "builds"),
        "RAVEN_COMPILE_SLOT_DIR": str(directory / "slots"),
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_CONFIG_SYSTEM": os.devnull,
    }


def finished(result):
    return (result.returncode, sorted(re.findall(r"Finished (\d+) tests?", result.stdout + result.stderr)),
            sorted(re.findall(r"\bpa\.failed\b", result.stdout + result.stderr)))


def t5(directory, binary):
    p = Shared(directory, binary, faults=True)
    for variant, flags in (("threaded", ()), ("inline", (INLINE,))):
        before = p.count()
        p.prepare(variant)
        require(p.count() - before == 1, "expected one shared compilation")
        before = p.count()
        shared = [p.run(name, flags, args=None if name != "pa" else ("-tests:pa.good,pa.good_more",))
                  for name in ("pa", "pb", "pc")]
        require(p.count() == before, "expected only one shared compilation for the three packages")
        before = p.count()
        small = [p.run(name, flags, args=None if name != "pa" else ("-tests:pa.good,pa.good_more",),
                       env={"RAVEN_SHARED_TESTS": "off"}) for name in ("pa", "pb", "pc")]
        require(p.count() - before == 3, "expected three standalone compilations")
        shared_failed = p.run("pa", flags, ("-tests:pa.failed",), code=1)
        small_failed = p.run("pa", flags, ("-tests:pa.failed",), {"RAVEN_SHARED_TESTS": "off"}, code=1)
        for left, right in zip([*shared, shared_failed], [*small, small_failed], strict=True):
            require(finished(left) == finished(right), f"shared and small verdict differ\n{shown(left)}\n{shown(right)}")
        print(f"T5 {variant}: 1 shared build, 3 small builds, matching results", flush=True)


def t6(directory, binary):
    p = Shared(directory, binary)
    p.prepare()
    p.compiled(0)
    file = p.project / "odin/pa/test.odin"
    original = file.read_bytes()
    stat = file.stat()
    file.write_bytes(original.replace(b"original", b"changed!"))
    os.utime(file, ns=(stat.st_atime_ns, stat.st_mtime_ns))
    require("changed! 1" in p.compiled(1).stdout, "changed source got an old result")
    file.write_bytes(original)
    os.utime(file, ns=(stat.st_atime_ns, stat.st_mtime_ns))
    p.compiled(0)
    added = p.project / "odin/pa/added.odin"
    write(added, 'package pa\nimport "core:testing"\n@(test) extra :: proc(t: ^testing.T) {}\n')
    p.compiled(1, args=("-tests:pa.extra",))
    added.unlink()
    p.compiled(0)
    result = p.run(flags=("-define:MODE=2",))
    require("original 2" in result.stdout, f"changed define got the wrong program\n{shown(result)}")
    changed_compiler = directory / "other-odin"
    write(changed_compiler, p.wrapper_text)
    changed_compiler.chmod(0o700)
    p.compiled(1, env={"RAVEN_TOOL_ODIN": str(changed_compiler)})
    p.compiled(0)
    small_operands = [args[1] for event, _, args in p.events()[1:] if event == "start"][1:]
    require(all(Path(path).name == "pa" for path in small_operands), f"expected only small pa builds: {small_operands}")


def t11(directory, binary):
    p = Shared(directory, binary)
    def run(*args, env=None, code=0):
        return p.call([p.binary, "builds", "tests", "--run", *args], env, code)
    before = p.count()
    result = run("threaded", "--", "-threads:2")
    require(p.count() - before == 1, "expected one compilation for the whole run")
    require(finished(result)[1] == ["6"], f"expected all six tests in one process\n{shown(result)}")
    for name in ("pa", "pb", "pc"):
        require(f"selected {name} original" in result.stdout, shown(result))
    before = p.count()
    run("threaded")
    require(p.count() == before, "expected the whole run to reuse its program")
    p.run("pb", args=None)
    require(p.count() == before, "expected a package request to reuse the same program")
    run("threaded", "--", "-tests:pa.good", code=2)
    run("--list", code=2)
    run("unknown", code=2)
    off = run("threaded", env={"RAVEN_SHARED_TESTS": "off"}, code=2)
    require("RAVEN_SHARED_TESTS is off" in off.stderr, shown(off))
    bad = p.project / "odin/pb/bad.odin"
    write(bad, 'package pb\nimport "core:testing"\n@(test) wrong :: proc(t: ^testing.T) {testing.expect(t, false, "deliberate test failure")}\n')
    result = run(code=None)
    require(result.returncode != 0, f"whole run hid a failed test\n{shown(result)}")
    require("shared threaded: 3 packages, failed" in result.stderr and "shared inline: 3 packages, failed" in result.stderr,
            f"expected both programs to run\n{shown(result)}")
    write(bad, 'package pb\nimport "core:os"\nimport "core:testing"\n@(test) wrong :: proc(t: ^testing.T) {os.exit(0)}\n')
    result = run("threaded", code=None)
    require(result.returncode != 0 and DONE in result.stderr, f"whole run accepted an early exit\n{shown(result)}")
    # pc imports pb, so the program still compiles the tests of pb.
    write(p.project / "odin/pc/uses.odin", 'package pc\n@(require) import "../pb"\n')
    p.config["tests"]["apart"] = {"odin/pb": "ends its process"}
    p.save()
    result = run("threaded")
    require(finished(result)[1] == ["4"] and "not run: odin/pb: ends its process" in result.stderr,
            f"expected pb to be named and left out\n{shown(result)}")


def process_gone(pid):
    result = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True,
                            text=True, timeout=TIMEOUT)
    return result.returncode != 0 or result.stdout.lstrip().startswith("Z")


def t7(directory, binary):
    p = Shared(directory, binary, faults=True)
    for variant, flags in (("threaded", ()), ("inline", (INLINE,))):
        p.prepare(variant)
        for policy in ("require", "off"):
            env = {"RAVEN_SHARED_TESTS": policy}
            result = p.run(flags=flags, args=("-threads:1", "-tests:pa.a_quits,pa.b_two"), env=env, code=None)
            require(result.returncode != 0 and DONE in result.stderr and not (p.project / "unexpected").exists(),
                    f"early exit accepted ({variant}/{policy})\n{shown(result)}")
            for test in ("missing", "crash", "leak"):
                result = p.run(flags=flags, args=(f"-tests:pa.{test}",), env=env, code=None)
                require(result.returncode != 0, f"{test} accepted ({variant}/{policy})\n{shown(result)}")
                if test == "missing":
                    require("No test found" in result.stderr + result.stdout, shown(result))
                if test == "leak":
                    require("Memory failure" in result.stderr + result.stdout, shown(result))
            p.run(flags=flags, env=env)
    pid_file = p.project / "test-pid"
    with p.child(p.args(args=("-tests:pa.hold",))) as (process, log):
        wait_for(lambda: pid_file.is_file() and pid_file.read_text(), "running test")
        pid = int(pid_file.read_text())
        try:
            process.kill()
            require(process.wait(timeout=TIMEOUT) == -signal.SIGKILL, str(log))
            wait_for(lambda: process_gone(pid), "killed test process")
        finally:
            if not process_gone(pid):
                os.kill(pid, signal.SIGKILL)
                wait_for(lambda: process_gone(pid), "test process cleanup")
    print(f"T7 {sys.platform}: early exit, unknown test, crash and leak rejected; killed test stopped", flush=True)


def t8(directory, binary):
    for scenario in ("pass", "kill", "change"):
        p = Shared(directory / scenario, binary)
        if scenario == "change":
            p.prepare()
            output = Path(p.call([p.binary, "home"]).stdout.strip())
            records = [f for f in (output / "program-store/v1").iterdir() if re.fullmatch("[a-f0-9]{64}", f.name)]
            require(len(records) == 1, f"expected one stored shared program: {records}")
            old_record = records[0]
            hidden_record = p.directory / "saved-record"
            old_record.rename(hidden_record)
        (p.directory / "hold").touch()
        before = p.count()
        with ExitStack() as stack:
            builder, build_log = stack.enter_context(p.child([p.binary, "builds", "tests", "threaded"]))
            compiler = wait_for(lambda: p.starts()[before:] and p.starts()[before], "held shared compilation")
            requests = [stack.enter_context(p.child(p.args(flags=("--verbose",), args=("-tests:pa.good",))))
                        for _ in range(4)]
            for _, path in requests:
                wait_for(lambda: "waiting for shared test compilation" in path.read_text(), f"shared key wait in {path}")
            if scenario == "kill":
                (p.directory / f"fail.{compiler}").touch()
                builder.kill()
                require(builder.wait(timeout=TIMEOUT) == -signal.SIGKILL, str(build_log))
                (p.directory / "release").touch()
                wait_for(lambda: p.completed(compiler) and process_gone(compiler), "killed builder's compiler exit")
            else:
                # Restore the old stored pass after the files change, while waiters still
                # hold the old key. Only a fresh capture rules out that old program.
                if scenario == "change":
                    source = p.project / "odin/pa/test.odin"
                    write(source, source.read_text().replace('"original"', '"changed!"'))
                    hidden_record.rename(old_record)
                (p.directory / "release").touch()
                require(builder.wait(timeout=TIMEOUT) == 0, build_log.read_text())
            for proc, path in requests:
                require(proc.wait(timeout=TIMEOUT) == 0, path.read_text())
                if scenario == "change":
                    require("changed! 1" in path.read_text(), f"shared request used an outdated program\n{path.read_text()}")
            if scenario == "pass":
                require(p.count() - before == 1, "shared waiters compiled small programs")
            elif scenario == "kill":
                require(p.count() - before == 2, "killed builder did not fall back to one small program")
            else:
                require(p.count() - before == 2, "changed source did not fall back to one small program")
    p = Shared(directory / "disk", binary)
    # Force the shared binary over a one-megabyte store on both platforms.
    payload = p.project / "odin/pb/payload"
    payload.write_bytes(b"x" * (2 << 20))
    write(p.project / "odin/pb/large.odin", 'package pb\nimport "core:fmt"\nimport "core:testing"\nimport "core:os"\npayload: []u8 = #load("payload")\n@(test) big :: proc(t: ^testing.T) {fmt.println(payload[len(os.args) % len(payload)])}\n')
    p.call([ODIN, "check", "odin/pb", "-vet", "-no-entry-point"])
    small = {"RAVEN_PROGRAM_STORE_MB": "1"}
    result = p.prepare(env=small)
    require("could not be kept for reuse" in result.stderr, shown(result))
    p.run(env=small)
    p.prepare(env=small | {"RAVEN_SHARED_TESTS": "require"}, code=1)


PLACE_BASE = '''[tasks."quint"]
run = """
quint test spec.qnt
bin/raven quint check spec.qnt
./tests/witnesses.py
"""
[tasks."lean"]
run = """
tool=$(mise which lean)
RAVEN_TOOL_LEAN="$tool" bin/raven lean olean a/P.lean
"$tool" -DwarningAsError=true --run a/V.lean
"""
'''
PLACE_PY = '''def check():
    lean = subprocess.check_output(["mise", "which", "lean"], text=True).strip()
    def invoke(log, *cmd):
        return subprocess.run(cmd)
    audit(invoke(log, lean, report))
    compare("Lean", invoke(log, lean, "--run", vectors))
'''


def t9(directory, binary):
    directory.mkdir(parents=True)
    env = fixture_env(directory)
    def call(argv, expected=0):
        return command(argv, directory, env, directory, expected)
    call(["git", "init", "-q"])
    write(directory / "mise.toml", PLACE_BASE)
    write(directory / "probe.py", PLACE_PY)
    write(directory / ".riela/check.py", 'run(["quint", "test", model])\n')
    write(directory / ".github/workflows/ci.yml", "steps:\n  - run: lake build\n")
    write(directory / "sub/check.py", 'run(["quint", "test", model])\n')
    call(["git", "update-index", "--add", "--cacheinfo", "160000",
          "e0851f18809aa5d31da3bed1ff44919a016f90e5", "sub"])
    config = {"version": 1, "outside": {"starters": ["tests/witnesses.py"]}}
    def save():
        write(directory / "raven.json", json.dumps(config))
    save()
    def places(code=0, json_output=False):
        return call([binary, "formal", "places", *(["--json"] if json_output else [])], code)
    output = places(1)
    declaration = json.loads(places(1, True).stdout)
    expected = {".github/workflows/ci.yml": 1, ".riela/check.py": 1,
                "mise.toml::quint": 3, "mise.toml::lean": 2, "probe.py::check": 2}
    require({key: info["count"] for key, info in declaration["places"].items()} == expected,
            f"unexpected inventory {declaration}")
    for label in ("new mise.toml::quint:3", "new mise.toml::lean:10", "new probe.py::check:5", "new .riela/check.py:1"):
        require(label in output.stdout, f"missing {label}\n{shown(output)}")
    for item in declaration["places"].values():
        item.update(reason="coverage", why="checks fixture traces")
    config["outside"] = declaration
    save()
    places()
    for file, original, line, key, below, above in (
        ("mise.toml", PLACE_BASE, "bin/raven quint check spec.qnt\n", "mise.toml::quint", 2, 4),
        ("mise.toml", PLACE_BASE, "./tests/witnesses.py\n", "mise.toml::quint", 2, 4),
        ("mise.toml", PLACE_BASE, '"$tool" -DwarningAsError=true --run a/V.lean\n', "mise.toml::lean", 1, 3),
        ("probe.py", PLACE_PY, "    audit(invoke(log, lean, report))\n", "probe.py::check", 1, 3),
        ("probe.py", PLACE_PY, '    compare("Lean", invoke(log, lean, "--run", vectors))\n', "probe.py::check", 1, 3),
    ):
        for replacement, count in (("", below), (line * 2, above)):
            write(directory / file, original.replace(line, replacement))
            out = places(1)
            require(re.search(rf"changed {re.escape(key)}:\d+: found {count}, declared", out.stdout), shown(out))
        write(directory / file, original)
    (directory / ".riela/check.py").unlink()
    stale = places(None, True)
    require(stale.returncode == 1 and ".riela/check.py" not in json.loads(stale.stdout)["places"],
            "removed place must be stale")
    require("stale .riela/check.py" in places(1).stdout, "removed place must be stale")


def t10(directory, binary):
    directory.mkdir(parents=True)
    env = fixture_env(directory)
    env.update(RAVEN_TOOL_LEAN=str(real_tool("lean")), RAVEN_TOOL_ODIN=ODIN)
    quint_log = directory / "quint.jsonl"
    quint = directory / "record" / "quint"
    write(quint, f"#!{sys.executable}\nimport json, os, sys\n"
                 f"with open({str(quint_log)!r}, 'a') as log: log.write(json.dumps(sys.argv[1:]) + '\\n')\n"
                 f"os.execv({str(QUINT)!r}, [{str(QUINT)!r}, *sys.argv[1:]])\n")
    quint.chmod(0o700)
    env["RAVEN_TOOL_QUINT"] = str(quint)
    # Ignore the recorder and its logs when Raven inventories the project.
    write(directory / ".gitignore", "record/\n*.log\n*.jsonl\nbuilds/\nslots/\n")
    command(["git", "init", "-q"], directory, env, directory)
    source = directory / "specs/m.qnt"
    text = model("m", "  run sample = init.expect(safe and not(never))\n  val never = false\n")
    write(source, text)
    quiet = "module quiet { val answer = 42 }\n"
    write(directory / "specs/quiet.qnt", quiet)
    write(directory / "proofs/P.lean", "theorem p : True := trivial\n")
    write(directory / "r/main.odin", 'package main\nimport "core:os"\nmain :: proc() {for path in os.args[1:] {if !os.is_file(path) {os.exit(1)}}}\n')
    config = {"version": 1, "models": {"specs/m.qnt": [
        {"samples": 6, "steps": 3, "traces": 2}, {"samples": 5, "steps": 4, "seed": 41}]},
        "replays": {"r": {"models": ["specs/m.qnt"], "inputs": []}}}
    def save():
        write(directory / "raven.json", json.dumps(config))
    def call(*args, code=0):
        return command([binary, *args], directory, env, directory, code)
    def coverage(*args, code=0, message=None):
        verdict = call("formal", "require", *args, code=None)
        diagnostic = ("no pass control: source changed" if message == "no pass for the current files" else
                      "typecheck-only model covered a simulation" if message == "Raven only typechecks" else
                      "unexpected coverage status")
        require(verdict.returncode == code, f"{diagnostic}: gave {verdict.returncode}, wanted {code}: {args}\n{shown(verdict)}")
        if message:
            require(message in verdict.stderr + verdict.stdout, shown(verdict))
        return verdict
    save()
    call("verify", "--jobs", "2")
    before = quint_log.read_text().splitlines()
    coverage("model", "specs/m.qnt", "--samples", "5", "--steps", "3", "--seed", "0", "--seed", "41",
             "--witness", "never=sample", "--runs", "sample",
             "and", "model", "specs/m.qnt", "--replay", "r", "--traces", "2",
             "and", "proof", "proofs/P.lean", "--theorems", "1",
             "and", "model", "specs/quiet.qnt")
    for args in (("--samples", "7"), ("--seed", "42"), ("--invariant", "other"),
                 ("--replay", "r", "--seed", "41")):
        coverage("model", "specs/m.qnt", *args, code=1, message="not covered")
    coverage("proof", "proofs/P.lean", "--theorems", "2", code=1, message="not covered")
    after = quint_log.read_text().splitlines()[len(before):]
    require(not any(json.loads(line)[:1] in (["run"], ["test"], ["typecheck"]) for line in after),
            f"formal require reran Quint: {after}")
    write(source, text + "// new source identity\n")
    coverage("model", "specs/m.qnt", "--samples", "5", code=1, message="no pass for the current files")
    write(source, text)
    del config["replays"]["r"]["inputs"]
    save()
    coverage("model", "specs/m.qnt", "--replay", "r", code=1, message="its pass is not kept")
    coverage("--planned", "model", "specs/m.qnt", "--replay", "r", message="planned, not shown to have passed")
    config["replays"].clear()
    config["models"]["specs/m.qnt"] = {"samples": 1000, "steps": 60}
    save()
    write(source, quiet.replace("quiet", "m"))
    call("verify", "specs/m.qnt")
    coverage("model", "specs/m.qnt", "--samples", "1000", "--steps", "60", code=1, message="Raven only typechecks")
    for args in (("--samples", "1"), ("--seed", "12345"), ("--traces", "1")):
        coverage("model", "specs/quiet.qnt", *args, code=1, message="Raven only typechecks")


@dataclass(frozen=True)
class Mutation:
    path: str
    old: str
    new: str
    case: str
    diagnostic: str


MUTATIONS = {
    "M1": Mutation("formal/test_programs.odin", 'return strings.has_prefix(flag, "-thread-count:")',
                   'return strings.has_prefix(flag, "-define:") || strings.has_prefix(flag, "-thread-count:")',
                   "T6", "changed define got the wrong program"),
    "M2": Mutation("formal/test_programs.odin", "for item, index in packages {",
                   "for item, index in packages {\n\t\tif index == len(packages)-1 {continue}",
                   "T5", "No test found"),
    "M3": (Mutation("cli/odin_runner.odin", "if raven_atexit(raven_early) != 0",
                    "if false", "T7", "early exit accepted")
           if sys.platform == "darwin" else
           Mutation("cli/builds_odin_posix.odin", "if n == 1 && mark[0] == 1 {return 0}",
                    "if n <= 1 {return 0}", "T7", "early exit accepted")),
    "M4": Mutation("formal/places.odin", "case v.found == 0: v.state = .Stale",
                   "case v.found == 0: v.state = .Declared", "T9", "removed place must be stale"),
    "M5": Mutation("cli/formal_cmd.odin", "passed[i] = choice.reusable",
                   "passed[i] = choice.reusable || plan.parts[i].kind != .Tool",
                   "T10", "no pass control: source changed"),
    "M6": Mutation("cli/builds_tests.odin", "updated, _ := shared_capture(opts, inputs)",
                   "updated := now", "T8", "shared request used an outdated program"),
    "M7": Mutation("formal/cover.odin", "if simulation && !part.simulate",
                   "if simulation && !part.simulate && part.path == \"\"", "T10", "typecheck-only model covered a simulation"),
    "M8": Mutation("formal/cover.odin", "if len(alias) == 0 || len(ts) != len(alias) {return false}",
                   """if len(alias) > 0 {
        for _, start in ts {
            if start + len(alias) > len(ts) {break}
            matched := true
            for item, i in alias {matched = matched && is_word(ts[start+i], item.text)}
            if matched {return true}
        }
    }
    if len(alias) == 0 || len(ts) != len(alias) {return false}""",
                   "T4", 'witness "init.expect(not(w.late))"'),
    "M9": Mutation("formal/places.odin", '"refute", "check", "typecheck"',
                   '"refute", "typecheck"', "T9", "unexpected inventory"),
    "M10": Mutation("formal/places.odin", "if bound != .None {\n\t\t\t\tnext :=",
                    "if bound != .None && false {\n\t\t\t\tnext :=", "T9", "unexpected inventory"),
    "M11": Mutation("cli/builds_tests.odin", "if result == 0 {result = code}", "_ = code",
                    "T11", "whole run hid a failed test"),
    "M12": Mutation("cli/builds_tests.odin", 'append(&run_arguments, strings.to_string(selection))',
                    'append(&run_arguments, "-threads:1")', "T11", "the test program ended before"),
}


CASES = {"T5": t5, "T6": t6, "T7": t7, "T8": t8, "T9": t9, "T10": t10, "T11": t11}


def mutate(directory, name):
    mutant = MUTATIONS[name]
    tree = directory / name
    tree.mkdir()
    packages = ("formal",) if mutant.case == "T4" else (
        "cli", "formal", "reuse", "quint-odin", "ir", "support", "lean-odin", "tests/parity_native/spec")
    for package in packages:
        shutil.copytree(ROOT / package, tree / package, ignore=shutil.ignore_patterns("raven-boot"))
    replace(tree / mutant.path, mutant.old, mutant.new)
    if mutant.case == "T4":
        command([ODIN, "check", tree / "formal", "-vet", "-no-entry-point"], ROOT, None, tree)
        target = tree / "formal-test"
        command([ODIN, "build", tree / "formal", "-build-mode:test", "-vet", "-o:none",
                 MEMORY, f"-out:{target}"], ROOT, None, tree)
        result = command([target, "-tests:formal.one_owner_coverage"], ROOT, None, tree, 1)
        require(mutant.diagnostic in result.stdout + result.stderr, shown(result))
    else:
        target = native_build(tree, ODIN, tree / "cli", "raven")
        try:
            CASES[mutant.case](tree / "fixture", target)
        except (AssertionError, Failed) as failure:
            require(mutant.diagnostic in str(failure), f"{name} failed for a different reason: {failure}")
        else:
            raise AssertionError(f"{name} survived {mutant.case}")
    print(f"{name} rejected by {mutant.case}", flush=True)


def main(args):
    selected = args or list(CASES)
    require(all(name in CASES for name in selected), "select T5, T6, T7, T8, T9, T10 or T11")
    output = ROOT / ".raven"
    root = Path(tempfile.mkdtemp(prefix="one-owner-", dir=output)).resolve()
    print(f"one-owner logs {root}", flush=True)
    def run_case(name):
        CASES[name](root / name, RAVEN)
        print(f"{name} passed", flush=True)
    with ThreadPoolExecutor(max_workers=3) as pool:
        jobs = [pool.submit(run_case, name) for name in selected if name != "T8"]
        for job in jobs:
            job.result()
    if "T8" in selected:
        run_case("T8")
    def controls():
        with ThreadPoolExecutor(max_workers=3) as pool:
            jobs = [pool.submit(mutate, root, name) for name in MUTATIONS if name != "M6"]
            for job in jobs:
                job.result()
        mutate(root, "M6")
    if not args:
        gate("test:one-owner", len(selected),
             [Anchor(name, mutant.path, mutant.old) for name, mutant in MUTATIONS.items()],
             controls, root=ROOT)


if __name__ == "__main__":
    main(sys.argv[1:])
