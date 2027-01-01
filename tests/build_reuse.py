"""Exercise the Odin program store with real builds and independently counted compiler invocations."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from check_modes import controls
from fault_controls import Anchor, gate
import tempfile
import time

from verify_reuse import (ROOT, RAVEN, command, native_build, real_tool, replace,
                          require, reuse_rule_proof, shown, unit_and_proof, write)


TIMEOUT = 1800
SPEC = ROOT / "specs/program_store.qnt"
PROOF = ROOT / "proofs/ReuseRuleProofs.lean"
REGRESSION = ROOT / "tests/build_reuse/fresh-publish.itf.json"
VANISHED = ROOT / "tests/build_reuse/vanished-work.itf.json"
MEMORY = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
ODIN = str(real_tool("odin"))
CLANG = real_tool("clang")
AR = real_tool("ar")
QUINT = real_tool("quint")

WRAPPER = r'''
import json
import os
from pathlib import Path
import subprocess
import sys
import time

control = Path(CONTROL)
args = sys.argv[1:]
if args[:1] != ["build"]:
    os.execv(ODIN, [ODIN, *args])

def mark(event):
    with (control / "compiler.jsonl").open("a") as log:
        log.write(json.dumps([event, os.getpid(), args]) + "\n")

mark("start")
with (control / "compiler-environment.jsonl").open("a") as log:
    names = ("LANG", "LC_ALL", "LC_CTYPE", "TZ", "ODIN_X", "ODIN_CHECK_JOBS")
    log.write(json.dumps({name: os.environ.get(name) for name in names}) + "\n")
try:
    if (control / "hold").exists():
        deadline = time.monotonic() + 1800
        while not (control / "release").exists() and not (control / f"release.{os.getpid()}").exists():
            if time.monotonic() >= deadline:
                sys.exit(90)
            time.sleep(.02)
    if (control / "fail").exists():
        print("controlled compiler failure", file=sys.stderr)
        sys.exit(23)
    code = subprocess.run([ODIN, *args], timeout=1800).returncode
    sys.exit(code if code >= 0 else 128 - code)
finally:
    mark("end")
'''

APP = r'''
package app
import "core:fmt"
import "core:testing"
import "core:os"
import "core:sys/posix"
import "core:time"
import "../lib"
import "extra:colour"

foreign import numbers "libnum.a"
foreign numbers { num :: proc "c" () -> i32 --- }

LIMIT :: #config(LIMIT, 3)
TABLE :: #load("table.txt", string)
VERSION :: "original"

ran :: proc(name: string) {
    f, err := os.open("ran", {.Write, .Create, .Append}, {.Read_User, .Write_User})
    if err == nil {
        os.write_string(f, name)
        os.close(f)
    }
}

@(test)
a :: proc(t: ^testing.T) {
    ran("a\n")
    rows := #load_directory("rows")
    fmt.printfln("values %s %s %s %s %d %d %d", VERSION, lib.NAME, colour.NAME, TABLE, len(rows), LIMIT, num())
}

@(test)
b :: proc(t: ^testing.T) {ran("b\n")}

@(test)
hold :: proc(t: ^testing.T) {
    ran("hold\n")
    exe, err := os.get_executable_path(context.temp_allocator)
    if err == nil {_ = os.write_entire_file("active", exe)}
    for !os.exists("leave") { time.sleep(20*time.Millisecond) }
}

@(test)
failed :: proc(t: ^testing.T) {testing.expect(t, false, "controlled failed test")}

@(test)
killed :: proc(t: ^testing.T) {posix.kill(posix.getpid(), .SIGKILL)}

@(test)
exit_now :: proc(t: ^testing.T) {
    buf: [1]byte
    n, _ := os.read(os.stdin, buf[:])
    fmt.printfln("stdout %c", buf[0] if n > 0 else byte('-'))
    fmt.eprintln("stderr")
    os.exit(7)
}
'''

PROG = r'''
package main
import "core:fmt"
import "core:os"
import "core:time"
TABLE :: #load("table.txt", string)
main :: proc() {
    if len(os.args) > 1 && os.args[1] == "hold" {
        _ = os.write_entire_file("active", TABLE)
        for !os.exists("leave") {time.sleep(20*time.Millisecond)}
    }
    buf: [1]byte
    n, _ := os.read(os.stdin, buf[:])
    fmt.printfln("stdout %s %c", TABLE, buf[0] if n > 0 else byte('-'))
    fmt.eprintfln("stderr %s", TABLE)
    os.exit(7)
}
'''


def wait_for(predicate, description):
    deadline = time.monotonic() + TIMEOUT
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(.02)
    raise AssertionError(f"timed out waiting for {description}")


class Project:
    def __init__(self, directory, binary=RAVEN):
        self.directory = directory
        self.project = directory / "my project"
        self.project.mkdir(parents=True)
        self.binary = binary
        self.log = directory / "compiler.jsonl"
        self.wrapper = directory / "odin"
        write(self.wrapper, f"#!/usr/bin/env python3\nODIN = {ODIN!r}\nCONTROL = {str(directory)!r}\n" + WRAPPER)
        self.wrapper.chmod(0o700)
        self.env = {key: value for key, value in os.environ.items()
                    if not key.startswith(("RAVEN_", "ODIN_"))}
        self.env.update(RAVEN_BUILD_ROOT=str(directory / "builds"),
                        RAVEN_COMPILE_SLOT_DIR=str(directory / "slots"),
                        RAVEN_TOOL_ODIN=str(self.wrapper))
        for path, text in {
            "app/main.odin": APP,
            "app/platform.odin": "#+build linux\npackage app\nPLATFORM :: 1\n",
            "app/table.txt": "abc",
            "app/rows/first": "one",
            "lib/value.odin": 'package lib\nNAME :: "lib"\n',
            "vendor/colour/value.odin": 'package colour\nNAME :: "blue"\n',
            "prog/main.odin": PROG,
            "prog/table.txt": "abc",
        }.items():
            write(self.project / path, text)
        self.archive(3)
        self.store = Path(self.call([self.binary, "home", "--create"]).stdout.strip()) / "program-store/v1"

    def archive(self, n, target="app/libnum.a"):
        src = self.directory / "num.c"
        obj = self.directory / "num.o"
        write(src, f"int num(void) {{ return {n}; }}\n")
        self.call([CLANG, "-c", src, "-o", obj])
        self.call([AR, "rcs", self.project / target, obj])

    def call(self, argv, env=None, code=0):
        return command(argv, self.project, self.env | (env or {}), self.directory, code)

    def args(self, kind, path, flags, args):
        extra = ("-collection:extra=vendor", MEMORY) if kind == "test" else ()
        return [self.binary, "builds", "odin", kind, path, "-o:none", *extra, *flags,
                *(("--", *args) if args is not None else ())]

    def run(self, kind="test", path="app", flags=(), args=("-tests:a",), env=None, code=0):
        return self.call(self.args(kind, path, flags, args), env, code)

    def events(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def count(self):
        return sum(event == "start" for event, *_ in self.events())

    def starts(self):
        return [pid for event, pid, _ in self.events() if event == "start"]

    def completed(self, pid):
        return any(event == "end" and compiler == pid for event, compiler, _ in self.events())

    def must_compile(self, count, **kwargs):
        old = self.count()
        result = self.run(**kwargs)
        require(self.count() - old == count, f"expected {count} compiles, got {self.count() - old}\n{shown(result)}")
        return result

    def records(self):
        return list(self.store.glob("[0-9a-f]" * 64))

    def objects(self):
        return list((self.store / "objects").glob("[0-9a-f]" * 64))

    def prep(self):
        """Check the test fixture before first linking it."""
        self.call([ODIN, "check", "app", "-no-entry-point", "-collection:extra=vendor", MEMORY, "-vet"])

    @contextmanager
    def child(self, argv, env=None, stderr=None):
        with tempfile.NamedTemporaryFile(dir=self.directory, prefix="child-", suffix=".log", delete=False) as log:
            path = Path(log.name)
            log.write((repr(list(map(str, argv))) + "\n").encode())
            log.flush()
            process = subprocess.Popen(list(map(str, argv)), cwd=self.project,
                                       env=self.env | (env or {}), stdin=subprocess.DEVNULL,
                                       stdout=log, stderr=subprocess.STDOUT if stderr is None else stderr)
            try:
                yield process, path
            finally:
                if process.poll() is None:
                    (self.directory / "release").touch()
                    (self.project / "leave").touch()
                try:
                    code = process.wait(timeout=TIMEOUT)
                except subprocess.TimeoutExpired:
                    process.kill()
                    code = process.wait(timeout=TIMEOUT)
                    log.write(f"\nexit {code} after timeout\n".encode())
                    raise
                log.write(f"\nexit {code}\n".encode())

    @contextmanager
    def start(self, *, kind="test", path="app", flags=(), args=("-tests:a",), env=None, stderr=None):
        with self.child(self.args(kind, path, flags, args), env, stderr) as child:
            yield child


def b1(p):
    p.prep()
    start = time.monotonic()
    p.must_compile(1)
    first = time.monotonic() - start
    start = time.monotonic()
    p.must_compile(0, path="./app")
    second = time.monotonic() - start
    p.must_compile(0, path="app/")
    require((p.project / "ran").read_text() == "a\n" * 3, "test must run on each cache hit")
    print(f"B1 cold {first:.2f}s, warm {second:.2f}s", flush=True)


def b2(p):
    p.must_compile(1)
    env = {}
    flags = []
    def check(expected=None):
        output = p.must_compile(1, flags=flags, env=env)
        if expected:
            require(expected in output.stdout, shown(output))
        p.must_compile(0, flags=flags, env=env)

    replace(p.project / "app/main.odin", '"original"', '"changed!"')
    check("values changed!")
    replace(p.project / "lib/value.odin", '"lib"', '"two"')
    check("changed! two")
    replace(p.project / "vendor/colour/value.odin", '"blue"', '"gold"')
    check("two gold")
    replace(p.project / "app/platform.odin", ":: 1", ":: 2")
    check()
    write(p.project / "app/table.txt", "xyz")
    check("gold xyz")
    write(p.project / "app/rows/second", "two")
    check("xyz 2 3 3")
    p.archive(8)
    check("xyz 2 3 8")
    flags.append("-define:LIMIT=4")
    check("xyz 2 4 8")
    flags.append("-vet")
    check()
    shutil.copytree(p.project / "vendor", p.project / "other vendor")
    flags.append("-collection:other=other vendor")
    source = p.project / "app/main.odin"
    replace(source, '"extra:colour"', '"other:colour"')
    check()
    flags.append("-extra-linker-flags:" + ("-Wl,-dead_strip" if sys.platform == "darwin" else "-pthread"))
    check()
    env["LIBRARY_PATH"] = str(p.project)
    check()
    env["SOURCE_DATE_EPOCH"] = "1"
    check()
    with p.wrapper.open("a") as f:
        f.write("\n")
    check()
    table = p.project / "app/table.txt"
    stat = table.stat()
    table.write_text("XYZ")
    os.utime(table, ns=(stat.st_atime_ns, stat.st_mtime_ns))
    check("gold XYZ")

    (p.project / "linklibs").mkdir()
    p.archive(9, "linklibs/libravennum.a")
    replace(source, '"libnum.a"', '"system:ravennum"')
    flags = [f for f in flags if not f.startswith("-extra-linker-flags:")]
    flags.append("-extra-linker-flags:-Llinklibs")
    check("XYZ 2 4 9")
    p.archive(10, "linklibs/libravennum.a")
    check("XYZ 2 4 10")


def b3(p):
    p.must_compile(1)
    for path in p.project.rglob("*"):
        os.utime(path)
    p.must_compile(0)
    write(p.project / "unrelated.txt", "outside the closure")
    p.must_compile(0, env={"FOO": "1"}, args=("-tests:b", "-threads:1", "-seed:6"))


def b4(p):
    p.must_compile(1)
    (p.project / "ran").unlink()
    one = p.must_compile(0, args=("-tests:app.a", "-seed:7"))
    require((p.project / "ran").read_text() == "a\n" and "is: 7." in one.stderr, shown(one))
    (p.project / "ran").unlink()
    both = p.must_compile(0, args=("-tests:app.a,app.b", "-threads:2", "-seed:7"))
    require("with 2 threads" in both.stderr and "is: 7." in both.stderr, shown(both))
    require(sorted((p.project / "ran").read_text().splitlines()) == ["a", "b"], shown(both))
    for option in ("-threads:0", "-threads:-1", "-seed:-1", "-seed:18446744073709551616"):
        p.must_compile(0, args=(option,), code=2)


def b5(p):
    p.must_compile(1)
    (p.project / "ran").unlink()
    for arg, code in (("-tests:nope", 1), ("-tests:a,nope", 1), ("-tests:", 255)):
        got = p.must_compile(0, args=(arg,), code=code)
        if code == 1:
            require("nope" in got.stderr, shown(got))
        require(not (p.project / "ran").exists(), "a test ran even though one requested test was missing")


def direct(p, argv, data=b""):
    result = subprocess.run(argv, cwd=p.project, env=p.env, input=data, capture_output=True, timeout=TIMEOUT)
    with tempfile.NamedTemporaryFile(dir=p.directory, prefix="direct-", suffix=".log", delete=False) as log:
        log.write(f"{list(map(str, argv))!r}\nexit {result.returncode}\nstdout\n".encode() +
                  result.stdout + b"\nstderr\n" + result.stderr)
    return result


def b6(p):
    p.must_compile(1, args=("-tests:failed",), code=1)
    p.must_compile(0, args=("-tests:killed",), code=-signal.SIGKILL)
    stored = Path(p.must_compile(1, kind="build", path="prog", args=None).stdout.strip())
    prog = direct(p, [stored], b"Z")
    require((prog.returncode, prog.stdout, prog.stderr) == (7, b"stdout abc Z\n", b"stderr abc\n"), prog)
    quiet = ("-define:ODIN_TEST_LOG_LEVEL=error",)
    existing = set(p.objects())
    p.must_compile(1, flags=quiet, args=("-tests:exit_now",), code=7)
    test_prog = (set(p.objects()) - existing).pop() / "app"
    for name, code in (("exit_now", 7), ("killed", -signal.SIGKILL)):
        args = (f"-tests:{name}", "-seed:7")
        process = direct(p, p.args("test", "app", quiet, args), b"Q")
        baseline = direct(p, [test_prog, *args], b"Q")
        require((process.returncode, process.stdout, process.stderr) ==
                (code, baseline.stdout, baseline.stderr), (process, baseline))
        if name == "exit_now":
            require((process.stdout, process.stderr) == (b"stdout Q\n", b"stderr\n"), process)


def b7(p):
    source = p.project / "prog/main.odin"
    original = source.read_text()
    def uncertain(text, reason, flags=(), code=0):
        source.write_text(text)
        for _ in range(2):
            result = p.must_compile(1, kind="build", path="prog", flags=flags, args=None, code=code)
            require(reason in result.stderr, shown(result))
            require(not p.records(), p.records())

    uncertain(original.replace('#load("table.txt"', '#load(TABLE_PATH') + '\nTABLE_PATH :: "table.txt"\n',
              "cannot resolve Odin load")
    uncertain(original + "\nSTAMP :: ODIN_COMPILE_TIMESTAMP\n", "ODIN_COMPILE_TIMESTAMP")
    uncertain(original + '\n@(extra_linker_flags="-lm") foreign import c "system:c"\n', "extra_linker_flags")
    uncertain(original, "cannot identify inputs of Odin flag", ("-warnings-as-errors",))
    write(p.project / "prog/empty.s", "\n")
    uncertain(original + '\nwhen false { foreign import asm_file "empty.s" }\n', "assembler source")
    # Darwin ar cannot create thin archives. An imported, unused thin marker still audits the scan.
    write(p.project / "prog/thin.a", "!<thin>\n")
    uncertain(original + '\nwhen false { foreign import thin "thin.a" }\n', "thin archive")


def b8(p, *, duplicate=False):
    hold = p.directory / "hold"
    release = p.directory / "release"
    hold.touch()
    before = p.count()
    with p.start() as (first, firstlog):
        wait_for(p.starts, "first compiler")
        with p.start(flags=("--verbose",)) as (second, secondlog):
            wait_for(lambda: "raven: waiting for another compilation" in secondlog.read_text(), "second caller at key lock")
            require(p.count() == before + 1 and second.poll() is None, (p.events(), secondlog))
            release.touch()
            require(first.wait(TIMEOUT) == second.wait(TIMEOUT) == 0, (firstlog, secondlog))
    require(p.count() == (2 if duplicate else 1), p.events())
    require((p.project / "ran").read_text() == "a\na\n", "both callers must run")
    if duplicate:
        return
    release.unlink()
    (p.directory / "fail").touch()
    before = p.count()
    with p.start(flags=("-define:LIMIT=4",)) as (first, firstlog):
        wait_for(lambda: p.count() == 2, "first failing compiler")
        with p.start(flags=("-define:LIMIT=4", "--verbose")) as (second, secondlog):
            wait_for(lambda: "raven: waiting for another compilation" in secondlog.read_text(), "second caller at failing compiler's key lock")
            require(p.count() == before + 1 and second.poll() is None, (p.events(), secondlog))
            release.touch()
            require(first.wait(TIMEOUT) == second.wait(TIMEOUT) == 23, (firstlog, secondlog))
            require("controlled compiler failure" in firstlog.read_text() and
                    "controlled compiler failure" in secondlog.read_text(), (firstlog, secondlog))
    require(p.count() == 3, p.events())


def b9(p):
    (p.directory / "hold").touch()
    with p.start() as (caller, log):
        old = wait_for(p.starts, "compiler of killed caller")[0]
        abandoned = tuple((p.store / "work").iterdir())
        caller.kill()
        require(caller.wait(TIMEOUT) == -signal.SIGKILL, log)
        require(not p.records(), p.records())
        (p.directory / "release").touch()
        wait_for(lambda: p.completed(old), "orphaned compiler exit")
        p.must_compile(1)
        require(all(not path.exists() for path in abandoned), abandoned)
    p.must_compile(0)


def b10(p):
    source = p.project / "app/main.odin"
    okay = source.read_text()
    source.write_text(okay + "\nsyntax error\n")
    p.must_compile(1, code=1)
    require(not p.records() and not p.objects(), "compiler failure published a product")
    source.write_text(okay)
    p.must_compile(1)
    p.must_compile(0)


def b11(p):
    source = p.project / "app/table.txt"
    for changed_back in (False, True):
        version = "old" if changed_back else "abc"
        source.write_text(version)
        (p.directory / "hold").touch()
        before = p.count()
        flags = (f"-define:LIMIT={int(changed_back) + 5}",)
        with p.start(flags=flags) as (child, log):
            wait_for(lambda: p.count() > before, "compiler before inputs change")
            source.write_text("new")
            if changed_back:
                source.write_text(version)
            (p.directory / "release").touch()
            require(child.wait(TIMEOUT) == 0 and "inputs changed during compilation" in log.read_text(), log)
        (p.directory / "hold").unlink()
        (p.directory / "release").unlink()
        p.must_compile(1, flags=flags)
        p.must_compile(0, flags=flags)


def b12(p):
    p.must_compile(1)
    with p.start(args=("-tests:hold",)) as (older, log):
        active = p.project / "active"
        oldpath = Path(wait_for(lambda: active.read_text() if active.is_file() else "",
                                "older program path"))
        p.must_compile(1, flags=("--fresh",))
        require(oldpath.is_file(), oldpath)
        (p.project / "leave").touch()
        require(older.wait(TIMEOUT) == 0, log)
    p.must_compile(0)


def b13(p, *, evicts_held=False):
    def flag(n):
        return (f"-define:LIMIT={n}",)

    p.must_compile(1, flags=flag(4))
    first = p.objects()
    p.must_compile(1, flags=flag(5))
    require(len(first) == 1 and len(p.objects()) == 2, p.objects())
    unit = 1 << 20
    limit = (sum((path / "app").stat().st_size for path in p.objects()) + unit - 1) // unit
    env = {"RAVEN_PROGRAM_STORE_MB": str(limit)}
    p.must_compile(1, env=env, flags=flag(6))
    require(not first[0].exists() and len(p.objects()) == 2, p.objects())
    total = sum(path.stat().st_size for obj in p.objects() for path in obj.iterdir() if path.is_file())
    require(total <= limit * unit, total)
    with p.start(flags=flag(5), args=("-tests:hold",), env=env) as (one, onelog):
        active = p.project / "active"
        wait_for(active.is_file, "first held program")
        active.unlink()
        with p.start(flags=flag(6), args=("-tests:hold",), env=env) as (two, twolog):
            wait_for(active.is_file, "second held program")
            prior = set(p.objects())
            original = {file: file.read_bytes() for obj in prior for file in obj.iterdir() if file.is_file()}
            result = p.must_compile(1, flags=flag(7), env=env)
            if evicts_held:
                require(len(prior - set(p.objects())) == 1, shown(result))
            else:
                require("full" in result.stderr and "values original" in result.stdout, shown(result))
                require(set(p.objects()) == prior, shown(result))
                require({file: file.read_bytes() for obj in prior for file in obj.iterdir() if file.is_file()}
                        == original, "the held objects changed")
            (p.project / "leave").touch()
            require(one.wait(TIMEOUT) == two.wait(TIMEOUT) == 0, (onelog, twolog))

    if evicts_held:
        return
    printed = Path(p.must_compile(1, kind="build", path="prog", args=None, env=env).stdout.strip())
    p.must_compile(1, flags=flag(8), env=env)
    require(printed.is_file(), printed)


def b14(p):
    p.must_compile(1)
    p.records()[0].write_text("cut")
    p.must_compile(1)
    for damage in ("byte", "missing", "link"):
        product = p.records()[0].read_text().split("program ")[1].split()[0]
        path = p.store / "objects" / product / "app"
        if damage == "byte":
            path.chmod(0o700)
            with path.open("r+b") as binary:
                binary.seek(-1, os.SEEK_END)
                previous = binary.read(1)
                binary.seek(-1, os.SEEK_END)
                binary.write(bytes([previous[0] ^ 1]))
            path.chmod(0o500)
        else:
            path.unlink()
            if damage == "link":
                path.symlink_to(p.wrapper)
        result = p.must_compile(1)
        require("values original lib blue abc 1 3 3" in result.stdout, shown(result))
        p.must_compile(0)


@contextmanager
def terminal():
    import pty

    master, slave = pty.openpty()
    try:
        os.set_blocking(master, False)
        received = bytearray()

        def read():
            try:
                received.extend(os.read(master, 65536))
            except BlockingIOError:
                pass
            return received.decode(errors="replace")

        yield slave, read
    finally:
        os.close(slave)
        os.close(master)


def b15(p):
    from contextlib import ExitStack
    for i in range(3):
        shutil.copytree(p.project / "prog", p.project / f"prog{i}")
    for slots in (1, 2):
        (p.directory / "hold").touch()
        prior = p.count()
        with ExitStack() as stack:
            terminals = [stack.enter_context(terminal()) for _ in range(3)]
            children = [stack.enter_context(p.start(kind="build", path=f"prog{i}", args=None,
                                                    flags=("--fresh", "--slots", str(slots)), stderr=slave))
                        for i, (slave, _) in enumerate(terminals)]
            wait_for(lambda: p.count() >= prior + slots, "compilers filling slots")
            wait_for(lambda: any(f"waiting for one of {slots}" in read() for _, read in terminals),
                     "caller blocked by slot limit")
            require(p.count() == prior + slots, p.events())
            (p.directory / "release").touch()
            for child, log in children:
                require(child.wait(TIMEOUT) == 0, log)
        active = 0
        for event, *_ in p.events()[prior*2:]:
            active += 1 if event == "start" else -1
            require(0 <= active <= slots, p.events())
        require(active == 0, p.events())
        (p.directory / "release").unlink()

    prior = p.count()
    with p.start(kind="build", path="prog0", args=None, flags=("--fresh", "--slots", "1")) as (dead, log):
        first = wait_for(lambda: p.starts()[prior:], "slot held by compiler")[0]
        dead.kill()
        require(dead.wait(TIMEOUT) == -signal.SIGKILL, log)
        with terminal() as (slave, read), p.start(
            kind="build", path="prog1", args=None, flags=("--fresh", "--slots", "1"), stderr=slave
        ) as (next_, nextlog):
            wait_for(lambda: "waiting for one of 1" in read(), "caller blocked by surviving compiler")
            require(p.count() == prior + 1, p.events())
            (p.directory / f"release.{first}").touch()
            second = wait_for(lambda: p.starts()[prior+1:], "slot becomes free")[0]
            require(p.completed(first), p.events())
            (p.directory / f"release.{second}").touch()
            require(next_.wait(TIMEOUT) == 0, nextlog)

    for verbose in ((), ("--verbose",)):
        prior = p.count()
        with p.start(kind="build", path="prog0", args=None, flags=("--fresh", "--slots", "1")) as (first, first_log):
            owner = wait_for(lambda: p.starts()[prior:], "slot held before nonterminal test")[0]
            with p.start(kind="build", path="prog1", args=None, flags=("--fresh", "--slots", "1", *verbose)) as (second, second_log):
                work = p.store / "work"
                wait_for(lambda: list(work.glob(f"{second.pid}.*")), "nonterminal caller reached compilation")
                time.sleep(.3)
                require(second.poll() is None and p.count() == prior + 1, "nonterminal caller did not wait")
                (p.directory / f"release.{owner}").touch()
                waiter = wait_for(lambda: p.starts()[prior+1:], "nonterminal slot released")[0]
                (p.directory / f"release.{waiter}").touch()
                require(second.wait(TIMEOUT) == 0, second_log)
                require("waiting for one of" not in second_log.read_text(), "slot notice printed on nonterminal stderr")
            require(first.wait(TIMEOUT) == 0, first_log)


def b16(p):
    refused = ("-define:ODIN_TEST_NAMES=a", "-define:ODIN_TEST_THREADS=2", "-define:ODIN_TEST_RANDOM_SEED=7",
               "-out:file", "-build-mode:test", "-overlay:file", "-export-dependencies:json", "-show-system-calls",
               "-print-linker-flags", "-keep-temp-files", "-keep-executable", "--slots", "--slots=0")
    for option in refused:
        if option == "--slots=0":
            p.must_compile(0, flags=("--slots", "0"), args=None, code=2)
        else:
            p.must_compile(0, flags=(option,), args=None, code=2)
    p.must_compile(0, kind="build", path="prog", args=("arg",), code=2)
    p.must_compile(0, env={"RAVEN_PROGRAM_STORE_MB": "0"}, code=2)
    p.call([p.binary, "builds", "odin", "test"], code=2)
    p.call([p.binary, "builds", "odin", "test", "-pkg"], code=2)
    require(not p.store.exists(), "refused invocation wrote store")


def b17(p):
    (p.project / "bin").mkdir()
    flags = ["-out:bin/gen"]
    if sys.platform == "darwin":
        flags.append("-debug")
    first = p.must_compile(1, kind="build", path="prog", args=None, flags=flags)
    require(first.stdout == "bin/gen\n", shown(first))
    program = p.project / "bin/gen"
    with p.child([program, "hold"]) as (old, log):
        wait_for((p.project / "active").is_file, "copied program running")
        write(p.project / "prog/table.txt", "def")
        p.must_compile(1, kind="build", path="prog", args=None, flags=flags)
        (p.project / "leave").touch()
        require(old.wait(TIMEOUT) == 7 and "stdout abc" in log.read_text(), log)
    output = direct(p, [program], b"z")
    require(output.stdout == b"stdout def z\n", output)
    if sys.platform == "darwin":
        dwarf = real_tool("dwarfdump")
        exe = p.call([dwarf, "--uuid", program])
        symbols = p.call([dwarf, "--uuid", f"{program}.dSYM"])
        require(exe.stdout.split()[1] == symbols.stdout.split()[1], (exe.stdout, symbols.stdout))


def b18(p):
    root = Path(p.call([ODIN, "root"]).stdout.strip())
    modified = p.directory / "unknown Odin"
    modified.mkdir()
    (modified / "base").symlink_to(root / "base", target_is_directory=True)
    (modified / "core").mkdir()
    for child in (root / "core").iterdir():
        if child.name == "testing":
            shutil.copytree(child, modified / "core/testing")
        else:
            (modified / "core" / child.name).symlink_to(child, target_is_directory=child.is_dir())
    replace(modified / "core/testing/runner.odin", 'else if arg == "-help" {', 'else if arg == "-help"  {')
    # Make a package with two ordinary tests so running without names always terminates.
    write(p.project / "small/main.odin", 'package small\nimport "core:testing"\n@(test) a :: proc(t: ^testing.T) {}\n')
    env = {"ODIN_ROOT": str(modified)}
    result = p.must_compile(0, path="small", env=env, code=2)
    require("cannot take -tests:" in result.stderr, shown(result))
    p.must_compile(1, path="small", args=None, env=env)


def b19(p):
    path = p.project / "app/main.odin"
    with path.open("a") as file:
        file.write('''
@(test)
environment :: proc(t: ^testing.T) {
    fmt.printfln("test environment %s %s", os.get_env_alloc("ODIN_X", context.temp_allocator),
                os.get_env_alloc("LANG", context.temp_allocator))
}
''')
    p.must_compile(1)
    env = {"LANG": "ja_JP.UTF-8", "LC_ALL": "ja_JP.UTF-8", "LC_CTYPE": "en_US.UTF-8",
           "TZ": "Asia/Tokyo", "ODIN_X": "caller", "ODIN_CHECK_JOBS": "3"}
    for settings in [{name: value} for name, value in env.items()] + [env]:
        p.must_compile(0, env=settings)
    result = p.must_compile(1, env=env, flags=("--fresh",), args=("-tests:environment",))
    require("test environment caller ja_JP.UTF-8" in result.stdout, shown(result))
    observed = json.loads((p.directory / "compiler-environment.jsonl").read_text().splitlines()[-1])
    require(observed == {"LANG": "C.UTF-8", "LC_ALL": "C.UTF-8", "TZ": "UTC", "LC_CTYPE": None,
                         "ODIN_X": None, "ODIN_CHECK_JOBS": None}, str(observed))


def b20(p):
    if os.geteuid() == 0:
        print("B20 skipped as root", flush=True)
        return
    objects = p.store / "objects"
    objects.mkdir(parents=True)
    objects.chmod(0o500)
    try:
        result = p.must_compile(1)
        require("values original" in result.stdout and (p.project / "ran").read_text() == "a\n", shown(result))
        require("program not shared: cannot rename" in result.stderr and
                "errno 13" in result.stderr and f"{objects}/" in result.stderr, shown(result))
        require(not any(objects.iterdir()), "a partial object was published")
    finally:
        objects.chmod(0o700)


CASES = (b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16, b17, b18, b19, b20)


def units_and_proof(directory, shared_baseline):
    binary = directory / "cli-unit"
    command([ODIN, "check", "cli", "-vet", MEMORY], ROOT, None, directory)
    command([ODIN, "build", "cli", "-build-mode:test", "-vet", MEMORY, "-o:none", f"-out:{binary}"],
            ROOT, None, directory)
    command([binary, "-tests:test_builds_odin_runner_patch,test_builds_odin_arguments"], ROOT, None, directory)
    if not shared_baseline:
        unit_and_proof(directory, ODIN)


def simulate(spec, invariant, directory, *, expected=0, traces=None):
    args = [QUINT, "run", spec, "--backend", "rust", "--invariant", invariant, "--max-samples", "300",
            "--max-steps", "45", "--seed", "42", "--verbosity", "1"]
    if traces:
        args += ["--n-traces", "160", "--out-itf", traces / "{seq}.itf.json"]
    return command(args, ROOT, None, directory, expected)


def model(directory):
    result = command([RAVEN, "quint", "verify", SPEC, "--invariant", "safe"], ROOT, None, directory)
    require("holds safe: veil, 10965 states" in result.stdout, shown(result))
    print(result.stdout.strip(), flush=True)
    replay = native_build(directory, ODIN, "tests/build_reuse/replay", "replay")
    trace_dir = directory / "traces"
    trace_dir.mkdir()
    simulate(SPEC, "safe", directory, traces=trace_dir)
    traces = sorted(trace_dir.glob("*.itf.json"))
    require(len(traces) == 160, f"expected 160 traces, got {len(traces)}")
    command([replay, directory, REGRESSION, VANISHED, *traces], ROOT, None, directory)
    for invariant in ("neverShared", "neverOlder", "neverFull", "neverDangling", "neverVanished"):
        result = command([RAVEN, "quint", "refute", SPEC, invariant], ROOT, None, directory)
        require(f"violated {invariant}:" in result.stdout, shown(result))
    return traces


NATIVE_MUTATIONS = {
    "n1": ("reuse/rule/program.odin", " && same_digest(named.digest, found.digest)", ""),
    "n3": ("reuse/program.odin", "return program_open(s, fresh, now, name, allocator)", "return {}, false"),
    "n4": ("reuse/program.odin", "lock_fd(file, false, false, false, false, allocator, &errno)",
           "lock_fd(file, true, false, false, false, allocator, &errno)"),
    "n5": ("reuse/odin_walk.odin", "for name in add_directory(c, path, false) {",
           "for name in ([]string{}) {"),
    "n6": ("cli/odin_runner.odin", "if !found { missing = true", "if !found { _ = &missing"),
    "n9": ("cli/builds_odin_inputs.odin",
           '!strings.has_prefix(name, "RAVEN_") && env_use({.Tools, {.Compile}}, name) == .Key',
           '(!strings.has_prefix(name, "RAVEN_") && env_use({.Tools, {.Compile}}, name) == .Key) || strings.has_prefix(name, "ODIN_")'),
    "n7": ("cli/builds_odin_inputs.odin", 'reuse.add_value(c, fmt.aprintf("flag.%d", i), arg)',
           '_ = i'),
}


def lean_mutant(tree, logs, theorem):
    (tree / "proofs/extracted").mkdir(parents=True)
    shutil.copy(PROOF, tree / "proofs")
    command([ROOT / "bin/raven-ir", "extract-lean", "--module", "ReuseRule", tree / "reuse/rule",
             "-o", tree / "proofs/extracted/ReuseRule.lean"], ROOT, None, logs)
    result = command([ROOT / "bin/raven-lean", "prove", "proofs/ReuseRuleProofs.lean"], tree, None, logs, 1)
    source = PROOF.read_text().splitlines()
    diagnosed = set()
    for file, line, error in re.findall(r"^([^\n]+?\.lean):(\d+):\d+: error: ([^\n]+)",
                                        result.stdout + result.stderr, re.M):
        require(Path(file).name == PROOF.name, shown(result))
        declaration = next((entry for entry in reversed(source[:int(line)])
                            if re.match(r"^(theorem|def|structure|namespace|end)\b", entry)), "")
        name = declaration.split()[1] if declaration.startswith("theorem ") else ""
        if theorem == "program_reuse_iff" and name == "may_reuse_program_eq":
            require(error.startswith(("Type mismatch", "Not a definitional equality", "Tactic `rfl` failed")), shown(result))
        else:
            allowed = ("Tactic", "'change'", "Type mismatch", "Not a definitional equality", "unsolved goals")
            require(name == theorem and error.startswith(allowed), shown(result))
            diagnosed.add(name)
    require(diagnosed == {theorem}, shown(result))


def mutation_case(project, key):
    if key == "n9":
        try:
            b19(project)
        except Exception as error:
            require("expected 0 compiles, got 1" in str(error), str(error))
            return
        raise AssertionError("n9 survived")
    if key == "n1":
        project.must_compile(1)
        product = project.records()[0].read_text().split("program ")[1].split()[0]
        path = project.store / "objects" / product / "app"
        path.chmod(0o700)
        with path.open("r+b") as file:
            file.seek(-1, os.SEEK_END)
            prev = file.read(1)
            file.seek(-1, os.SEEK_END)
            file.write(bytes([prev[0] ^ 1]))
        path.chmod(0o500)
        result = project.run(code=None)
        require(project.count() == 1 and "compiled each time:" not in result.stderr, shown(result))
        return
    if key == "n3":
        b8(project, duplicate=True)
        return
    if key == "n4":
        b13(project, evicts_held=True)
        return
    if key in ("n5", "n7"):
        project.must_compile(1)
        if key == "n5":
            write(project.project / "app/rows/new", "new")
        flags = ("-define:LIMIT=4",) if key == "n7" else ()
        result = project.must_compile(0, flags=flags)
        require("abc 1 3 3" in result.stdout, shown(result))
        return
    if key == "n6":
        project.must_compile(1, args=("-tests:a,nope",))
        require((project.project / "ran").read_text() == "a\n", "expected mutant to run a test on a missing name")
        return
    raise AssertionError(f"{key} survived")


MODEL_MUTATIONS = (
    ("p7", "not(p1 == 4 and h1 == o), not(p2 == 4 and h2 == o),", ""),
    ("needless", "phase(c) == 1, owner == 0, fresh(c) == 1 or not(stored),", "phase(c) == 1, owner == 0,"),
    ("owner", "phase(c) == 1, owner == 0, fresh(c) == 1 or not(stored),",
     "phase(c) == 1, fresh(c) == 1 or not(stored),"),
)
LIMIT_MUTATION = ("size <= limit && used <= limit - size", "used + size <= limit")
DEPENDENCY_MUTATION = ('reason = odin_compiler_witness(&before, work.dir, odin.root)', 'reason = ""')


def mutants(directory, traces, selected=None):
    for key, (file, old, new) in NATIVE_MUTATIONS.items():
        if selected is not None and key not in selected:
            continue
        tree = directory / key
        packages = ("cli", "reuse", "formal", "quint-odin", "ir", "support", "lean-odin",
                    "tests/parity_native/spec", "tests/build_reuse/replay")
        for package in packages:
            shutil.copytree(ROOT / package, tree / package)
        replace(tree / file, old, new)
        if key == "n5":
            replace(tree / "cli/builds_odin.odin", *DEPENDENCY_MUTATION)
        if key == "n1":
            lean_mutant(tree, directory, "program_reuse_iff")
        if key in ("n3", "n4"):
            replay_pkg = tree / "tests/build_reuse/replay"
            replay = native_build(directory, ODIN, replay_pkg, f"{key}-replay")
            result = command([replay, directory, REGRESSION, VANISHED, *traces], ROOT, None, directory, 1)
            expected_action = "share" if key == "n3" else "publish"
            require(f"action {expected_action} expected" in result.stderr + result.stdout, shown(result))
        binary = native_build(directory, ODIN, tree / "cli", f"{key}-raven")
        mutation_case(Project(directory / f"{key}-project", binary), key)
        print(f"{key.upper()} rejected", flush=True)

    if selected is not None:
        return

    tree = directory / "n2"
    shutil.copytree(ROOT / "reuse/rule", tree / "reuse/rule")
    replace(tree / "reuse/rule/program.odin", *LIMIT_MUTATION)
    lean_mutant(tree, directory, "fits_iff")
    print("N2 rejected", flush=True)

    for name, old, new in MODEL_MUTATIONS:
        path = directory / f"n8-{name}/program_store.qnt"
        write(path, SPEC.read_text())
        replace(path, old, new)
        result = simulate(path, "safe", directory, expected=1)
        require("Invariant violated" in result.stdout + result.stderr, shown(result))
    print("N8 rejected", flush=True)


STORE_MUTATIONS = {
    "c1": ("reuse/program_scan.odin", "if errno == STORE_NOENT {return {}, .Gone}",
           "// Treat disappearance as an I/O error."),
    "c2": ("reuse/program.odin", "if !unshared {", "if !unshared || err == .Full {"),
    "c3": ("reuse/rule/program.odin", "return roomy && (at >= now || now - at < RECENT_USE)", "return false"),
}


def store_controls(directory, traces):
    # Establish a fresh audited baseline before asking Lean to reject the retention mutant.
    reuse_rule_proof(directory)
    for key, (file, old, new) in STORE_MUTATIONS.items():
        tree = directory / key
        for package in ("reuse", "formal"):
            shutil.copytree(ROOT / package, tree / package)
        replace(tree / file, old, new)
        if key == "c3":
            lean_mutant(tree, directory, "spared_iff")
            package = tree / "reuse"
            unit = tree / "unit"
            command([ODIN, "check", package, "-no-entry-point", "-vet", MEMORY], ROOT, None, directory)
            command([ODIN, "build", package, "-build-mode:test", "-vet", MEMORY, "-o:none", f"-out:{unit}"],
                    ROOT, None, directory)
            failed = command([unit, "-tests:program_soft_limit"], ROOT, None, directory, 1)
            require(re.search(r"program_soft_limit\(\)\] expected os\.exists\(.* to be true, got false",
                              failed.stdout + failed.stderr), shown(failed))
        else:
            shutil.copytree(ROOT / "quint-odin", tree / "quint-odin")
            replay_pkg = tree / "tests/build_reuse/replay"
            shutil.copytree(ROOT / "tests/build_reuse/replay", replay_pkg)
            replay = native_build(directory, ODIN, replay_pkg, f"{key}-replay")
            inputs = [VANISHED] if key == "c1" else traces
            failed = command([replay, directory, *inputs], ROOT, None, directory, 1)
            action = "begin" if key == "c1" else "full"
            output = failed.stdout + failed.stderr
            require(f"action {action} expected" in output, shown(failed))
            if key == "c2":
                require("publishing program: Full" in output, shown(failed))
            if key == "c1":
                worker_pkg = tree / "tests/store_race/worker"
                shutil.copytree(ROOT / "tests/store_race/worker", worker_pkg)
                worker = native_build(directory, ODIN, worker_pkg, "c1-worker")
                failed = command([sys.executable, "-B", ROOT / "tests/store_race.py",
                                  "--control-worker", worker], ROOT, None, directory, 1)
                require(re.search(r"work_begin Io stat .+/work/.+ errno 2\b",
                                  failed.stdout + failed.stderr), shown(failed))
        print(f"{key.upper()} rejected", flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--shared-baseline", action="store_true",
                        help="formal and reuse unit tests and the reuse proof passed as mise dependencies")
    parser.add_argument("cases", nargs="*", help="b1 through b20, model, unit, mutants, store-controls, or n9")
    args = parser.parse_args()
    directory = Path(tempfile.mkdtemp(prefix="build reuse ", dir=ROOT / ".raven"))
    print(f"Complete command logs under {directory.resolve()}", flush=True)

    def acceptance(case):
        case(Project(directory / case.__name__))
        print(f"{case.__name__.upper()} passed", flush=True)

    if args.cases == ["n9"]:
        require(controls(), "set ODIN_CHECK_CONTROLS=1 to run source controls")
        acceptance(b19)
        mutants(directory, None, {"n9"})
        return
    if "mutants" in args.cases or "store-controls" in args.cases:
        require(controls(), "set ODIN_CHECK_CONTROLS=1 to run source controls")
    selected = [case for case in CASES if not args.cases or case.__name__ in args.cases or "mutants" in args.cases]
    valid = {case.__name__ for case in CASES} | {"model", "unit", "mutants", "store-controls"}
    require(set(args.cases) <= valid, f"unknown selection: {set(args.cases) - valid}")
    everything = not args.cases or "mutants" in args.cases
    with ThreadPoolExecutor(max_workers=3) as pool:
        replay = pool.submit(model, directory) if everything or {"model", "store-controls"} & set(args.cases) else None
        baseline = (pool.submit(units_and_proof, directory, args.shared_baseline)
                    if everything or "unit" in args.cases else None)
        checks = [pool.submit(acceptance, case) for case in selected]
        failed = []
        for job in [*checks, *(x for x in (baseline, replay) if x)]:
            try:
                job.result()
            except Exception as error:
                failed.append(error)
                print(f"FAIL {error}", file=sys.stderr, flush=True)
        if failed:
            raise SystemExit(1)
    if "mutants" in args.cases:
        mutants(directory, replay.result())
        store_controls(directory, replay.result())
    elif "store-controls" in args.cases:
        store_controls(directory, replay.result())
    elif everything:
        anchors = [Anchor(name, path, old) for name, (path, old, _) in NATIVE_MUTATIONS.items()]
        anchors += [Anchor("n2", "reuse/rule/program.odin", LIMIT_MUTATION[0]),
                    Anchor("n5", "cli/builds_odin.odin", DEPENDENCY_MUTATION[0])]
        anchors += [Anchor(f"n8-{name}", str(SPEC.relative_to(ROOT)), old) for name, old, _ in MODEL_MUTATIONS]
        anchors += [Anchor(name, path, old) for name, (path, old, _) in STORE_MUTATIONS.items()]

        def all_controls():
            mutants(directory, replay.result())
            store_controls(directory, replay.result())

        gate("test:build-reuse", len(selected) + 1, anchors, all_controls, root=ROOT)


if __name__ == "__main__":
    main()
