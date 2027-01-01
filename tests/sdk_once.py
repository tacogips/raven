"""Exercise the macOS SDK memo through the real compiler and verification runner."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from check_modes import modes
from fault_controls import Anchor, gate

TIMEOUT = 1800
ODIN = Path(shutil.which("odin")).resolve()
RAVEN = ROOT / "bin/raven"
XCRUN = "/usr/bin/xcrun"
SDK_ARGS = ("--sdk", "macosx", "--show-sdk-path")
SYSTEM_PATH = ":/usr/bin:/bin:/usr/sbin:/sbin"
FENCE = r'''(version 1)
(allow default)
(deny process-exec (literal "/usr/bin/xcrun") (literal "/usr/bin/clang")
                  (literal "/usr/bin/cc") (literal "/usr/bin/ld")
                  (literal "/usr/bin/dsymutil") (regex #"/usr/bin/xcodebuild$"))
'''
HELLO = 'package main\nimport "core:fmt"\nmain :: proc() {fmt.println("hello")}\n'
OBSERVE = '''package main
import "core:fmt"
import "core:os"
observed :: proc() -> string {
    return fmt.tprintf("runtime <%s> <%s> <%s> <%s>",
        os.get_env_alloc("PATH", context.temp_allocator),
        os.get_env_alloc("SDKROOT", context.temp_allocator),
        os.get_env_alloc("ODIN_CLANG_PATH", context.temp_allocator),
        os.get_env_alloc("RAVEN_SDK_PATH", context.temp_allocator))
}
'''
WRAPPER = '''
import json, os, subprocess, sys
from pathlib import Path
config = json.loads(Path(__file__).with_name("wrapper.json").read_text())
args = sys.argv[1:]
argv = [config["odin"], *args]
if args and args[0] == "build":
    names = ("PATH", "SDKROOT", "TOOLCHAINS", "DEVELOPER_DIR", "ODIN_CLANG_PATH",
             "RAVEN_SDK_PATH", "RAVEN_DSYMUTIL")
    with open(config["log"], "a") as log:
        log.write(json.dumps({name: os.environ.get(name) for name in names}) + "\\n")
    if config.get("stop"):
        sys.exit(1)
    if config["fenced"]:
        argv[:0] = ["/usr/bin/sandbox-exec", "-f", config["fence"]]
    if config.get("switch"):
        result = subprocess.run(argv, timeout=1800)
        if result.returncode == 0:
            link, destination = map(Path, config["switch"])
            link.unlink()
            link.symlink_to(destination)
        sys.exit(result.returncode)
os.execv(argv[0], argv)
'''


class Rejected(AssertionError):
    """An acceptance assertion failed at the named behavior."""


def expect(condition, behavior, details=""):
    if not condition:
        raise Rejected(behavior, details)


def write(path, text, executable=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    if executable:
        path.chmod(0o755)
    return path


class Case:
    def __init__(self, directory, raven, *, fenced=True):
        self.directory = directory
        self.raven = raven
        self.project = directory / "project"
        (self.project / "bin").mkdir(parents=True)
        self.home = directory / "home"
        self.home.mkdir()
        self.apple = self.home / ".cache/raven/apple"
        self.env = {
            "PATH": str(ODIN.parent) + SYSTEM_PATH,
            "HOME": str(self.home),
            "TMPDIR": str(directory),
            "RAVEN_BUILD_ROOT": str(directory / "builds"),
            "RAVEN_KEEP_TEST_SCRATCH": "1",
            "xcrun_db": str(directory / "apple.db"),
        }
        program = write(directory / "wrapper.py", WRAPPER)
        self.env["RAVEN_TOOL_ODIN"] = str(write(
            directory / "odin-wrapper",
            "#!/bin/sh\nexec " + shlex.join([sys.executable, str(program)]) + ' "$@"\n',
            executable=True,
        ))
        self.config = dict(odin=str(ODIN), log=str(directory / "compiler.jsonl"),
                           fence=str(write(directory / "fence.sb", FENCE)), fenced=fenced)
        self.configure()

    def configure(self, **settings):
        self.config.update(settings)
        write(self.directory / "wrapper.json", json.dumps(self.config))

    def observed(self):
        log = Path(self.config["log"])
        return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []

    def run(self, argv, *, code=0, behavior="process exit", **settings):
        env = self.env | settings
        result = subprocess.run(argv, cwd=self.project, env=env, capture_output=True,
                                text=True, timeout=TIMEOUT)
        with (self.directory / "commands.log").open("a") as log:
            log.write(f"$ {shlex.join(map(str, argv))}\n{result.stdout}{result.stderr}exit {result.returncode}\n")
        if code is not None:
            expect(result.returncode == code, behavior,
                   f"{argv}: exit {result.returncode}\n{result.stdout}{result.stderr}")
        return result

    def apple_query(self, *args, **settings):
        return self.run([XCRUN, *args], **settings).stdout.strip()

    def source(self, name="hello", text=HELLO):
        write(self.project / name / "main.odin", text)

    def build(self, name="hello", *flags, fence_raven=False, **settings):
        prefix = ["/usr/bin/sandbox-exec", "-f", self.config["fence"]] if fence_raven else []
        return self.run([*prefix, self.raven, "builds", "odin", "build", name, "-o:none",
                         "--verbose", f"-out:bin/{name}", *flags], **settings)

    def replay(self, text=HELLO):
        self.source("replay", text)
        write(self.project / "raven.json", json.dumps({
            "version": 1, "replays": {"replay": {"models": ["specs/replay.qnt"]}},
            "traces": {"traces": "replay"},
        }))
        write(self.project / "specs/replay.qnt",
              """module replay {
  var x: int
  action init = x' = 0
  action step = x' = x
  val safe = true
}
""")
        write(self.project / "traces/one.itf.json", '{"vars":["x"],"states":[{"x":0}]}\n')

    def verify(self, *, built, behavior="verify compiler identity", **settings):
        count = len(self.observed())
        r = self.run([self.raven, "verify", "--jobs", "1", "traces/one.itf.json"], **settings)
        expect(len(self.observed()) == count + int(built), behavior, r.stdout + r.stderr)
        expect("ok      replay replay" in r.stdout or "reused  replay replay" in r.stdout,
               "replay verdict", r.stdout)
        return r

    def memo(self):
        entries = sorted(p for p in self.apple.iterdir() if re.fullmatch("[a-f0-9]{64}", p.name))
        expect(len(entries) == 1, "one memo", entries)
        return entries[0]


def s1(c):
    c.source()
    c.build("hello", "-debug", behavior="fenced compiler")
    program = c.project / "bin/hello"
    expect(c.run([program]).stdout == "hello\n", "built program runs")
    expect(Path(str(program) + ".dSYM/Contents/Resources/DWARF/hello").is_file(), "fenced compiler", "missing debug symbols")
    sdk_version = c.apple_query("--sdk", "macosx", "--show-sdk-version")
    otool = c.apple_query("--find", "otool")
    load = c.run([otool, "-l", program]).stdout
    stamp = re.search(r"\bcmd LC_BUILD_VERSION\b.*?\bsdk (\S+)", load, re.S)
    expect(stamp and stamp[1].removesuffix(".0") == sdk_version.removesuffix(".0"), "SDK stamp", load)
    observed, = c.observed()
    sdk = c.apple_query(*SDK_ARGS)
    expect(observed["RAVEN_SDK_PATH"] == observed["SDKROOT"] == sdk, "SDK passed to Odin")
    expect(observed["ODIN_CLANG_PATH"] == c.apple_query("--sdk", "macosx", "--find", "clang"),
           "real clang passed to Odin")


def s2(c):
    c.source()
    c.source("other")
    c.build()
    memo = c.memo()
    fingerprint = (memo.stat().st_ino, memo.read_bytes())
    c.build("other", fence_raven=True)
    result = c.build(fence_raven=True)
    expect("raven: reused " in result.stderr and len(c.observed()) == 2, "cold and warm commands",
           result.stderr)
    expect(fingerprint == (memo.stat().st_ino, memo.read_bytes()), "memo left in place")


def s3(c):
    c.replay()
    listing = [c.raven, "verify", "--list", "traces/one.itf.json"]
    c.run(listing)
    expect(not c.apple.exists(), "read-only plan left no Apple memo")
    c.verify(built=True)
    memo = c.memo()
    inode = memo.stat().st_ino
    listed = c.run(listing)
    expect("would reuse  build replay" in listed.stdout and memo.stat().st_ino == inode,
           "read-only plan reused the same key", listed.stdout)
    clang = c.apple_query("--sdk", "macosx", "--find", "clang")
    body = "#!/bin/sh\nexec " + shlex.quote(clang) + ' "$@"\n'
    a = write(c.directory / "a", body + "# A\n", executable=True)
    b = write(c.directory / "b", body + "# B\n", executable=True)
    path_bin = c.directory / "compiler path"
    path_bin.mkdir()
    link = path_bin / "clang"
    link.symlink_to(a)
    path = {"PATH": str(path_bin) + ":" + c.env["PATH"]}
    c.verify(built=True, **path)
    c.verify(built=False, **path)
    link.unlink()
    link.symlink_to(b)
    c.verify(built=True, **path)

    fresh = path | {"RAVEN_BUILD_ROOT": str(c.directory / "switch-builds")}
    # A new project path gives the changed-during-build case an empty store.
    c.project = c.directory / "switch-project"
    c.project.mkdir()
    c.replay()
    link.unlink()
    link.symlink_to(a)
    c.configure(switch=[str(link), str(b)])
    c.verify(built=True, **fresh)
    expect(link.resolve() == b.resolve(), "wrapper switched clang")
    c.configure(switch=None)
    link.unlink()
    link.symlink_to(a)
    c.verify(built=True, **fresh)
    c.verify(built=False, **fresh)

    explicit = write(c.directory / "explicit clang", a.read_text(), executable=True)
    settings = {"ODIN_CLANG_PATH": str(explicit)}
    c.verify(built=True, **settings)
    c.verify(built=False, **settings)
    write(explicit, b.read_text(), executable=True)
    c.verify(built=True, **settings)


def s4(c):
    sdk = c.apple_query(*SDK_ARGS)
    clang = c.apple_query("--sdk", "macosx", "--find", "clang")
    settings = {"SDKROOT": sdk, "ODIN_CLANG_PATH": clang}
    expected = f'runtime <{c.env["PATH"]}> <{sdk}> <{clang}> <>'
    c.source("testenv", OBSERVE + '''
import "core:testing"
@(test)
observe :: proc(t: ^testing.T) {fmt.println(observed())}
''')
    result = c.run([c.raven, "builds", "odin", "test", "testenv", "-o:none", "--",
                    "-tests:observe"], **settings)
    expect(expected in result.stdout, "test runtime environment", result.stdout + result.stderr)
    c.replay(OBSERVE + 'main :: proc() {if os.write_entire_file("replay-env.txt", observed()) != nil {os.exit(1)}}\n')
    c.verify(built=True, **settings)
    expect((c.project / "replay-env.txt").read_text() == expected, "replay runtime environment")


def s5(c):
    c.source()
    sdk_alias = Path(c.apple_query(*SDK_ARGS)).with_name("MacOSX.sdk")
    expect(sdk_alias.exists(), "SDK alias", sdk_alias)
    cases = [("SDKROOT", str(sdk_alias)), ("ODIN_CLANG_PATH", "/usr/bin/clang"), ("TOOLCHAINS", "x")]
    clt = Path("/Library/Developer/CommandLineTools")
    if clt.is_dir():
        cases.append(("DEVELOPER_DIR", str(clt)))
    for name, value in cases:
        case = Case(c.directory / name, c.raven, fenced=name != "ODIN_CLANG_PATH")
        case.source()
        settings = {name: value}
        sdk = case.apple_query(*SDK_ARGS, **settings)
        case.build("hello", **settings)
        observed, = case.observed()
        expect(observed[name] == value and observed["RAVEN_SDK_PATH"] == sdk, "caller choice", observed)
        if name == "TOOLCHAINS":
            expect(not any(p.is_file() for p in case.apple.iterdir()), "custom toolchain left no memo")
    c.configure(stop=True)
    c.build("hello", "-target:linux_amd64", code=1)
    observed, = c.observed()
    expect(observed["RAVEN_SDK_PATH"] is None and observed["PATH"] == c.env["PATH"], "cross target")


def s6(c):
    c.source()
    c.build()
    memo = c.memo()
    good = memo.read_text()
    lines = good.splitlines(keepends=True)
    lines[2] = str(Path(lines[2].strip()).with_name("MacOSX1.0.sdk")) + "\n"
    for i, line in enumerate(lines):
        if "/../version.plist " in line:
            lines[i] = line.rsplit(" ", 1)[0] + " 1\n"
    for broken in ("".join(lines), good[:len(good)//2], ""):
        memo.write_text(broken)
        c.build("hello", "--fresh", behavior="bad memo rebuild")
        expect(memo.read_text() == good, "bad memo rebuild", memo.read_text())
    sdk = c.apple_query(*SDK_ARGS)
    expect(all(row["RAVEN_SDK_PATH"] == sdk for row in c.observed()),
           "repaired SDK")


def s7(c):
    for private in (False, True):
        cases = [Case(c.directory / f"private-{i}", c.raven) for i in range(4)] if private else [c] * 4
        jobs = []
        try:
            for i, case in enumerate(cases):
                name = f"hello{i}"
                case.source(name)
                args = [case.raven, "builds", "odin", "build", name, "-o:none", f"-out:bin/{name}"]
                with (case.directory / f"parallel-{i}.log").open("w") as log:
                    process = subprocess.Popen(args, cwd=case.project, env=case.env,
                                               stdout=log, stderr=subprocess.STDOUT)
                jobs.append((process, case.directory / f"parallel-{i}.log"))
            for process, log in jobs:
                code = process.wait(timeout=TIMEOUT)
                print(f"parallel child exit {code}: {log}", flush=True)
                expect(code == 0, "parallel builds", log.read_text())
        finally:
            for process, _ in jobs:
                if process.poll() is None:
                    process.kill()
                process.wait(timeout=TIMEOUT)
        expect(len({case.memo().read_bytes() for case in cases}) == 1, "equal concurrent memos")
        expect(not any(list(case.apple.rglob("*.new.*")) + list(case.apple.rglob(".new.*"))
                       for case in cases), "no temporary memo left")


def s8(c):
    c.configure(fenced=False)
    c.source()
    cache = c.home / ".cache"
    cache.mkdir(mode=0o500)
    try:
        c.build()
        observed, = c.observed()
        expect(observed["PATH"] == c.env["PATH"] and observed["RAVEN_SDK_PATH"] is None, "read-only fallback")
    finally:
        cache.chmod(0o700)
    invocations = c.directory / "custom-xcrun.log"
    custom = write(c.directory / "tools/xcrun",
                   "#!/bin/sh\nprintf '%s\\n' \"$*\" >> " + shlex.quote(str(invocations)) +
                   '\nexec /usr/bin/xcrun "$@"\n', executable=True)
    path = str(custom.parent) + ":" + c.env["PATH"]
    c.build("hello", "--fresh", PATH=path)
    observed = c.observed()[-1]
    expect(observed["PATH"] == path and observed["RAVEN_SDK_PATH"] is None, "custom xcrun fallback")
    expect("--sdk macosx --show-sdk-path" in invocations.read_text(), "custom xcrun used")


def s9(c):
    c.source()
    c.build()
    helper = next(c.apple.glob("helper-*")) / "xcrun"
    marker = "/fake/raven-sdk"
    settings = {"RAVEN_SDK_PATH": marker}
    exact = c.run([helper, *SDK_ARGS], **settings)
    expect(exact.stdout.strip() == marker, "helper exact query")
    for args in (("--sdk", "macosx", "--show-sdk-version"),
                 ("--sdk", "macosx", "--find", "clang"), (*SDK_ARGS, "--show-sdk-version")):
        real = c.run([XCRUN, *args], code=None, **settings)
        proxy = c.run([helper, *args], code=None, **settings)
        expect((real.stdout, real.returncode) == (proxy.stdout, proxy.returncode), "helper delegation", args)


def linux(c):
    c.configure(fenced=False)
    c.source()
    c.build()
    expect(not c.apple.exists(), "no Apple memo on Linux")


MUTATIONS = (
    ("M1", "cli/apple_tools.odin", '{"PATH=", a.helper, ":"}', '{"RAVEN_TEST_PATH=", a.helper, ":"}',
     s1, "fenced compiler"),
    ("M2", "cli/apple_tools.odin", 'if current != "" && current == text {', 'if text != "" {',
     s6, "bad memo rebuild"),
    ("M3", "cli/verify_reuse.odin", 'sdk = apple_key(&state.apple, c.allocator)',
     'sdk = info.sdk', None, None),
    ("M4", "cli/apple_tools.odin", '[ "$#" = 3 ] && [ "$1" = --sdk ] && [ "$2" = macosx ] && [ "$3" = --show-sdk-path ] && [ -n "$RAVEN_SDK_PATH" ]',
     '[ "$#" = 3 ]', s9, "helper delegation"),
    ("M5", "cli/apple_tools.odin", ' || apple_selection(known) != dev || apple_head(dev, allocator) != head',
     ' || head == ""', None, None),
    ("M6", "cli/verify_reuse.odin", 'if state.apple.ok {reuse_add_tool(state, &c, .Clang)}',
     'if false {reuse_add_tool(state, &c, .Clang)}', s3, "verify compiler identity"),
)


def mutant(directory, spec):
    name, file, old, new, case, behavior = spec
    folder = directory / name
    driver = Case(folder, RAVEN, fenced=False)
    tree = driver.project
    for package in ("cli", "formal", "reuse", "ir", "support", "quint-odin", "lean-odin", "tests/parity_native/spec"):
        shutil.copytree(ROOT / package, tree / package, ignore=shutil.ignore_patterns("raven-boot"))
    path = tree / file
    path.write_text(path.read_text().replace(old, new, 1))
    output = folder / "mutant"
    driver.run([ODIN, "check", "cli", "-vet"])
    args = [ODIN, "build" if case else "test", "cli", f"-o:{modes()[0]}", f"-out:{output}"]
    if case:
        driver.run(args)
        try:
            case(Case(folder / "case", output))
        except Rejected as exc:
            expect(exc.args[0] == behavior, f"{name} failed at the wrong assertion", exc)
        else:
            raise Rejected(f"{name} survived")
    else:
        result = driver.run([*args, "-define:ODIN_TEST_TRACK_MEMORY=false",
                             "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                             "--", "-tests:apple_tools_snapshot"], code=1)
        assertion = "expected !apple_test_capture" if name == "M3" else "accepted Replace"
        expect(assertion in result.stdout + result.stderr,
               f"{name} must fail its snapshot assertion", result.stdout + result.stderr)
    print(f"{name} rejected", flush=True)


def ordinary(directory, case):
    case(Case(directory / case.__name__, RAVEN))
    print(f"{case.__name__} passed", flush=True)


def main():
    directory = Path(tempfile.mkdtemp(prefix="sdk-once.", dir=ROOT / ".raven"))
    print(f"SDK check evidence: {directory.resolve()}", flush=True)
    cases = (s1, s2, s3, s4, s5, s6, s8, s9) if sys.platform == "darwin" else (linux,)
    with ThreadPoolExecutor(max_workers=3) as pool:
        list(pool.map(lambda case: ordinary(directory, case), cases))
    if sys.platform == "darwin":
        ordinary(directory, s7)
    anchors = [Anchor(name, file, old) for name, file, old, *_ in MUTATIONS]

    def controls():
        if sys.platform == "darwin":
            with ThreadPoolExecutor(max_workers=3) as pool:
                list(pool.map(lambda spec: mutant(directory, spec), MUTATIONS))

    gate("test:sdk-once", len(cases), anchors, controls, root=ROOT)


if __name__ == "__main__":
    main()
