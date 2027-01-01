"""Bootstrap integration tests, including source controls for the install races."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from check_modes import modes
from fault_controls import Anchor, gate

SCRIPT = ROOT / "support/build_raven.py"
RAVEN = ROOT / "bin/raven"
ODIN = shutil.which("odin")
TIMEOUT = 1800
PACKAGES = ("cli", "formal", "ir", "lean-odin", "quint-odin", "reuse", "support",
            "tests/parity_native/spec")

WRAPPER = r'''
import json, os, shutil, subprocess, sys, time
from pathlib import Path

args = sys.argv[1:]
odin = os.environ["TEST_REAL_ODIN"]
case = Path(os.environ["TEST_CASE"])
config = json.loads((case / "config.json").read_text())
if args == ["root"] and "root" in config:
    print(config["root"])
    sys.exit(0)
if args[0] != "build":
    os.execv(odin, [odin, *args])
source = Path(args[1]).parent
out = Path(next(arg[5:] for arg in args if arg.startswith("-out:")))
deps = Path(next(arg.split(":", 1)[1] for arg in args if arg.startswith("-export-dependencies-file:")))
with (case / "builds").open("a") as log:
    log.write(json.dumps(args) + "\n")
marker = source / "reuse/bootstrap-input"
state = marker.read_text() if marker.exists() else ""
if config.get("hold") == str(source):
    (case / "compiler-held").write_text(str(os.getpid()))
    until = time.monotonic() + 1800
    while not (case / "compiler-release").exists():
        if time.monotonic() > until:
            sys.exit(99)
        time.sleep(.02)
if config.get("fail"):
    sys.exit(config["fail"])
if config.get("real"):
    args[args.index("-o:size")] = "-o:" + config["mode"]
    result = subprocess.run([odin, *args], timeout=1800)
    if result.returncode == 0:
        (case / "original-deps.json").write_bytes(deps.read_bytes())
    sys.exit(result.returncode)
change = config.get("change")
if change == "once" and state == "A":
    marker.write_text("B")
elif change == "restore" and not (case / "restored").exists():
    marker.write_text("temporary")
    marker.write_text(state)
    (case / "restored").touch()
elif change == "always":
    marker.write_text(state + "x")
if config.get("hold") == str(source) and not out.parent.exists():
    sys.exit(0)
choice = config.get("outputs", {}).get(state, config["program"])
shutil.copy2(choice, out)
report = json.loads(Path(config["deps"]).read_text())
for field in ("source_files", "load_files"):
    report[field] = [str(source) + p[len(config["source"]):] if p.startswith(config["source"] + "/")
                     else config["root"] + p[len(config["real_root"]):]
                     if "root" in config and p.startswith(config["real_root"] + "/") else p
                     for p in report[field]]
if config.get("extra"):
    report["load_files"].append(config["extra"])
deps.write_text(json.dumps(report))
'''

FAKE = r'''
import os, shutil, sys, time
from pathlib import Path

case = Path(os.environ["TEST_CASE"])
exe = Path(__file__).resolve()
if sys.argv[1:] == ["self-link"]:
    if (case / "hold-link").exists() and LABEL == "A":
        late = exe.read_bytes() if os.getenv("TEST_LATE_INSTALL") else None
        (case / "link-held").write_text(str(os.getpid()))
        until = time.monotonic() + 1800
        while not (case / "link-release").exists():
            if time.monotonic() > until:
                sys.exit(99)
            time.sleep(.02)
        if late is not None:
            staged = exe.parent.parent / "late"
            staged.write_bytes(late)
            staged.chmod(0o755)
            staged.replace(exe.parent.parent / "raven")
        if not exe.parent.exists():
            sys.exit(0)
    if os.getenv("TEST_CHANGE_LINK"):
        path = Path(os.environ["TEST_CHANGE_LINK"])
        path.write_text(path.read_text() + "x")
    for name in ("ir", "lean", "quint"):
        (exe.parent / ("raven-" + name)).symlink_to("raven")
elif sys.argv[1:] == ["version"]:
    print(LABEL)
'''

class Rejected(AssertionError):
    pass


def expect(value, message, *detail):
    if not value:
        raise Rejected(message, *detail)


def tree_copy(source, target):
    for folder in PACKAGES:
        shutil.copytree(source / folder, target / folder,
                        ignore=shutil.ignore_patterns("raven-boot", "__pycache__"))


def import_script(path):
    spec = importlib.util.spec_from_file_location("build_raven", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def child_result(result, code=0):
    expect(result.returncode == code, "unexpected exit", result.args, result.returncode,
           result.stdout, result.stderr)
    return result


def until(predicate, label):
    deadline = time.monotonic() + TIMEOUT
    while not predicate():
        if time.monotonic() >= deadline:
            raise TimeoutError(label)
        time.sleep(.02)


def wait_pid(pidfile):
    pid = int(pidfile.read_text())

    def exited():
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return True
        return False

    until(exited, f"child {pid} exit")


class Case:
    def __init__(self, folder, baseline=None, script=SCRIPT):
        self.folder, self.script = folder, script
        self.module = import_script(script)
        self.home = folder / "home"
        self.home.mkdir(parents=True)
        self.root = folder / "store"
        self.store = self.root / "shared/raven/v1"
        self.wrapper = folder / "odin"
        self.executable(self.wrapper, WRAPPER)
        self.env = dict(os.environ, HOME=str(self.home), XDG_CONFIG_HOME=str(self.home / ".config"),
                        RAVEN_BUILD_ROOT=str(self.root), PATH=str(folder) + os.pathsep + os.environ["PATH"],
                        TEST_REAL_ODIN=ODIN, TEST_CASE=str(folder))
        for name in ("RAVEN_TOOL_ODIN", "RAVEN_PROGRAM_STORE_MB", "SDKROOT",
                     "TEST_LATE_INSTALL", "TEST_CHANGE_LINK"):
            self.env.pop(name, None)
        self.config = {"real": True, "mode": modes()[0]} if baseline is None else {
            "program": str(baseline.bin / "raven"), "deps": str(baseline.case.folder / "original-deps.json"),
            "source": str(baseline.source),
        }
        self.configure()
        self.a = Project(self, "a")

    @staticmethod
    def executable(path, body):
        path.write_text("#!" + sys.executable + "\n" + body)
        path.chmod(0o755)
        return path

    def fake(self, label):
        return self.executable(self.folder / f"fake-{label}", "LABEL = " + repr(label) + "\n" + FAKE)

    def configure(self, **kwargs):
        self.config.update(kwargs)
        (self.folder / "config.json").write_text(json.dumps(self.config))

    def builds(self):
        path = self.folder / "builds"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def records(self):
        return sorted(path for path in self.store.glob("*") if len(path.name) == 64 and path.is_file())


class Project:
    def __init__(self, case, relative):
        self.case = case
        self.path = case.folder / relative
        self.source = self.path / "vendor/raven"
        self.bin = self.path / "bin"
        self.marker = self.source / "reuse/bootstrap-input"
        tree_copy(ROOT, self.source)
        self.args = [sys.executable, "-B", case.script]

    def command(self, args, code=0, **env):
        result = subprocess.run(args, cwd=self.path, env=self.case.env | env, timeout=TIMEOUT,
                                text=True, capture_output=True)
        return child_result(result, code)

    def run(self, code=0, **env):
        return self.command(self.args, code, **env)

    def version(self):
        return self.command([self.bin / "raven", "version"]).stdout.strip()

    def key(self, **env):
        code = ("import runpy,sys; m=runpy.run_path(sys.argv[1]); "
                "from pathlib import Path; s,_,why,stable=m['snapshot'](Path(sys.argv[2]),sys.argv[3]); "
                "assert s[0] and stable,why; print(s[0])")
        return self.command([sys.executable, "-B", "-c", code, self.case.script, self.source,
                             env.get("RAVEN_TOOL_ODIN", self.case.wrapper)], **env).stdout.strip()

    @contextmanager
    def started(self, label, **env):
        path = self.case.folder / (label + ".log")
        with path.open("w+") as log:
            with subprocess.Popen(self.args, cwd=self.path, env=self.case.env | env,
                                  stdout=log, stderr=subprocess.STDOUT) as proc:
                try:
                    yield proc, path
                finally:
                    if proc.poll() is None:
                        proc.kill()
                    proc.wait(timeout=TIMEOUT)


def finished(proc, log, code=0):
    actual = proc.wait(timeout=TIMEOUT)
    text = log.read_text()
    expect(actual == code, "unexpected async exit", log, actual, text)
    return text


def assert_builds(case, count, message):
    expect(len(case.builds()) == count, message, case.builds())


def t1(c):
    a, b = c.a, Project(c, "deeper/b")
    expect(a.run().stderr == "", "complete witness on cold build")
    expect("reused" in b.run().stderr, "warm checkout did not reuse")
    assert_builds(c, 1, "one real build")
    expect("-o:size" in c.builds()[0], "requested production mode")
    binary = (a.bin / "raven").read_bytes()
    expect(binary == (b.bin / "raven").read_bytes(), "bit-identical installed copies")
    expect(os.fsencode(a.source) not in binary and os.fsencode(a.path) not in binary,
           "bootstrap binary contains checkout path")
    expect(a.version() == b.version() == "raven-cli 1", "real Raven version")
    expect(a.command([a.bin / "raven-ir", "--help"]).stdout, "working alias")

    def policy(root, **env):
        target = Path(a.command([a.bin / "raven", "builds", "path"], **env).stdout.strip())
        expect(target.parent == root, "Odin build root", target)
        code = "import runpy,sys; print(runpy.run_path(sys.argv[1])['store_directory']())"
        result = a.command([sys.executable, "-B", "-c", code, SCRIPT], **env)
        expect(Path(result.stdout.strip()) == root / "shared/raven/v1", "Python build root", result.stdout)

    policy(c.root)
    policy(c.home / ".builds/raven", RAVEN_BUILD_ROOT="")
    config = c.home / ".config/raven/config.toml"
    config.parent.mkdir(parents=True)
    for value in ("~/configured", "~/configured/{workspace-name}-{workspace-path-hash}"):
        config.write_text(f'[build]\nbuild-dir = "{value}"\n')
        policy(c.home / "configured", RAVEN_BUILD_ROOT="")


def t2(c):
    a = c.a
    a.run()
    exe = a.bin / "raven"
    before = exe.stat().st_ino
    expect(a.run().stderr == "", "unchanged run should be silent")
    alias = a.bin / "raven-ir"
    alias.unlink()
    a.run()
    expect(alias.is_file() and before == exe.stat().st_ino, "alias repair preserves executable")
    foreign = a.bin / "foreign"
    foreign.write_text("foreign")
    foreign.replace(exe)
    expect("reused" in a.run().stderr and a.version() == "raven-cli 1", "replaced Raven repaired")
    assert_builds(c, 1, "no additional compilation")


def t3(c):
    a, b = c.a, Project(c, "b")
    c.configure(hold=str(a.source))
    release = c.folder / "compiler-release"
    with a.started("first") as (first, first_log):
        try:
            until((c.folder / "compiler-held").exists, "first compiler hold")
            with b.started("second") as (second, second_log):
                until(lambda: "waiting for another checkout" in second_log.read_text(), "second waiting")
                release.touch()
                finished(first, first_log)
                finished(second, second_log)
        finally:
            release.touch()
    assert_builds(c, 1, "parallel caller compiled twice")
    expect(a.version() == b.version() == "raven-cli 1", "parallel installs work")


def t4(c):
    a, b = c.a, Project(c, "b")
    c.configure(hold=str(a.source))
    held, release = c.folder / "compiler-held", c.folder / "compiler-release"
    with a.started("killed") as (first, log):
        try:
            until(held.exists, "compiler alive when caller is killed")
            first.kill()
            finished(first, log, -signal.SIGKILL)
            b.run()
        finally:
            release.touch()
            if held.exists():
                wait_pid(held)
    assert_builds(c, 2, "second caller took over after kill")
    expect("reused" in a.run().stderr, "dead caller checkout reuses")
    expect(not list(a.bin.glob(".raven-build-*")), "dead caller directory reclaimed")

    fake_a, fake_b = c.fake("A"), c.fake("B")
    a.marker.write_text("A")
    c.configure(hold=None, outputs={"A": str(fake_a), "B": str(fake_b)})
    held, release = c.folder / "link-held", c.folder / "link-release"
    (c.folder / "hold-link").touch()
    with a.started("late") as (first, log):
        try:
            until(held.exists, "self-link alive when caller is killed")
            first.kill()
            finished(first, log, -signal.SIGKILL)
            a.marker.write_text("B")
            a.run()
        finally:
            release.touch()
            if held.exists():
                wait_pid(held)
    expect(a.version() == "B", "dead caller overwrote replacement")

    old = (a.bin / "raven").stat().st_ino
    a.marker.write_text("C")
    alias = a.bin / "raven-quint"
    alias.unlink()
    alias.mkdir()
    a.run(code=1)
    expect((a.bin / "raven").stat().st_ino == old, "failed alias installation replaced Raven")
    alias.rmdir()
    a.run()
    expect(a.version() == "raven-cli 1" and alias.exists(), "alias conflict repaired")


def t5(c):
    a = c.a
    a.run()
    a.marker.write_text("A")
    a.run()
    assert_builds(c, 2, "changed source was reused")
    a.marker.write_text("B")
    a.run()
    assert_builds(c, 3, "changed source bytes were reused")
    extra = a.source / "cli/new-input"
    extra.touch()
    a.run()
    assert_builds(c, 4, "new source was reused")
    root = Path(a.command([ODIN, "root"]).stdout.strip()).resolve()
    copied = c.folder / "compiler-root"
    for sub in ("base", "core"):
        shutil.copytree(root / sub, copied / sub)
    shutil.copy2(root / "odin", copied / "odin")
    c.configure(root=str(copied), real_root=str(root))
    a.run()
    assert_builds(c, 5, "new Odin root was reused")
    touched = next(p for p in (copied / "core").rglob("*.odin"))
    os.utime(touched, ns=(touched.stat().st_atime_ns, touched.stat().st_mtime_ns + 1_000_000_000))
    a.run()
    assert_builds(c, 6, "changed Odin root was reused")
    sdk = (a.command(["xcrun", "--show-sdk-path"]).stdout.strip() if sys.platform == "darwin"
           else str(c.folder / "other-sdk"))
    expect(not a.run(SDKROOT=sdk).stderr, "SDKROOT fixture disabled sharing")
    assert_builds(c, 7, "changed SDKROOT was reused")
    expect(not a.run(SDKROOT=sdk).stderr, "SDKROOT build did not record installation")
    assert_builds(c, 7, "SDKROOT fixture unexpectedly rebuilt")

    c.configure(outputs={"B": str(c.fake("B"))})
    other = c.executable(c.folder / "other-odin",
                         WRAPPER.replace('args = sys.argv[1:]',
                             'args = sys.argv[1:]\nif args[0] == "build":\n    args.append("-define:RAVEN_TEST_FAULTS=true")'))
    for query in ("version", "root"):
        expect(a.command([c.wrapper, query]).stdout == a.command([other, query]).stdout,
               "wrappers report the same tool metadata")
    a.run(SDKROOT=sdk, RAVEN_TOOL_ODIN=str(other))
    assert_builds(c, 8, "changed compiler wrapper was reused")
    expect(a.version() == "B", "selected compiler produced the installed binary")
    c.config.pop("root")
    c.configure()
    a.marker.unlink()
    extra.unlink()
    expect("reused" in a.run().stderr, "original state reused")
    assert_builds(c, 8, "original state compiled again")


def seed(c, key, binary):
    content = binary.read_bytes()
    digest = hashlib.sha256(b"raven\0" + content).hexdigest()
    obj = c.store / "objects" / digest / "raven"
    obj.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(binary, obj)
    body = f"raven-verify-record 1\nresult passed\nkey {key}\npart raven\nat {int(time.time())}\nprogram {digest} {len(content)}\n".encode()
    (c.store / "locks").mkdir(exist_ok=True)
    (c.store / key).write_bytes(body + b"sum " + hashlib.sha256(body).hexdigest().encode() + b"\n")


def t6_compile(c):
    a = c.a
    a.marker.write_text("A")
    c.configure(change="once", outputs={"A": str(RAVEN)})
    old_key = a.key()
    a.run()
    expect(not (c.store / old_key).exists(), "published a program under stale compile key")
    assert_builds(c, 2, "source change during compile did not retry")
    record, = c.records()
    binary = (a.bin / "raven").read_bytes()
    digest = hashlib.sha256(b"raven\0" + binary).hexdigest()
    expect(record.name == a.key() and f"program {digest} " in record.read_text()
           and binary == Path(c.config["program"]).read_bytes(), "B alone is installed and published")


def t6_install(c, hit, move_pin=False):
    a = c.a
    fake_a, fake_b = c.fake("A"), c.fake("B")
    a.marker.write_text("A")
    if move_pin:
        other = Project(c, "other-pin")
        other.marker.write_text("B")
        old_pin = a.path / "old-pin"
        a.source.rename(old_pin)
        a.source.symlink_to(old_pin, target_is_directory=True)
    if hit:
        seed(c, a.key(), fake_a)
    c.configure(outputs={"A": str(fake_a), "B": str(fake_b)})
    (c.folder / "hold-link").touch()
    held, release = c.folder / "link-held", c.folder / "link-release"
    with a.started("install") as (proc, log):
        try:
            until(held.exists, "waiting before installation")
            assert_builds(c, 0 if hit else 1, "unexpected build count before self-link")
            if move_pin:
                next_pin = a.source.with_name("next-pin")
                next_pin.symlink_to(other.source, target_is_directory=True)
                next_pin.replace(a.source)
            else:
                a.marker.write_text("B")
            release.touch()
            finished(proc, log)
        finally:
            release.touch()
    expect(a.version() == "B", "installed stale Raven after self-link")
    assert_builds(c, 1 if hit else 2, "source change after self-link did not retry")
    expect(a.run().stderr == "", "B install was recorded")


def t6(c):
    t6_compile(c)
    a = Project(c, "restore")
    a.marker.write_text("restored")
    c.configure(change="restore")
    a.run()
    assert_builds(c, 4, "change and restore during compile did not retry")

    old = a.bin / "raven"
    original = old.stat().st_ino
    records = c.records()
    a.marker.write_text("unstable")
    c.configure(change="always")
    expect("inputs keep changing" in a.run(code=1).stderr, "unstable compile diagnostic")
    assert_builds(c, 7, "unstable compile retry limit")
    expect(old.stat().st_ino == original and c.records() == records, "unstable compile changed installed Raven or store")

    for hit in (True, False):
        t6_install(Case(c.folder / f"late-{hit}", c.baseline, c.script), hit)

    t6_install(Case(c.folder / "moved-pin", c.baseline, c.script), True, move_pin=True)

    c.configure(change=None)
    a.marker.write_text("baseline")
    a.run()
    installed = [(p.name, p.lstat().st_ino) for p in sorted(a.bin.iterdir())]
    for source in ("hit", "hitx", "hitxx"):
        a.marker.write_text(source)
        seed(c, a.key(), c.fake("A"))
    a.marker.write_text("hit")
    count = len(c.builds())
    result = a.run(code=1, TEST_CHANGE_LINK=str(a.marker))
    expect(result.stderr.count("inputs changed, starting again") == 2 and
           "inputs keep changing" in result.stderr, "unstable cache hit diagnostic")
    assert_builds(c, count, "unstable hits compiled")
    expect(installed == [(p.name, p.lstat().st_ino) for p in sorted(a.bin.iterdir())],
           "unstable cache hits changed bin or aliases or stamp")


def t7(c):
    extra = c.folder / "unexpected-data"
    extra.touch()
    c.configure(extra=str(extra))
    expect(f"not shared: the compiler read {extra}" in c.a.run().stderr, "external dependency was accepted")
    expect(not c.records() and not (c.a.bin / ".raven-build.json").exists() and c.a.version() == "raven-cli 1",
           "unwitnessed build was shared or failed to install")


def t8(c):
    a = c.a
    a.run()
    exe = a.bin / "raven"
    obj, = c.store.glob("objects/*/raven")
    content = obj.read_bytes()
    for count, damage in enumerate((content[:100], content[:-1] + bytes([content[-1] ^ 1])), 2):
        obj.chmod(0o755)
        obj.write_bytes(damage)
        exe.unlink()
        result = subprocess.run(a.args, cwd=a.path, env=c.env, timeout=TIMEOUT, text=True, capture_output=True)
        assert_builds(c, count, "damaged object was reused")
        child_result(result)
        expect(obj.read_bytes() == content and a.version() == "raven-cli 1", "damaged object repaired")

    c.store.chmod(0o770)
    a.marker.write_text("private")
    expect("not shared:" in a.run().stderr, "insecure store did not fall back")
    c.store.chmod(0o700)
    a.marker.write_text("too-big")
    expect("not shared:" in a.run(RAVEN_PROGRAM_STORE_MB="1").stderr, "full store did not fall back")
    a.marker.write_text("bad-home")
    expect("not shared:" in a.run(RAVEN_BUILD_ROOT="~raven_bootstrap_nonexistent_user/store").stderr,
           "unresolvable store root did not fall back")
    expect(a.version() == "raven-cli 1", "fallback installed a working binary")
    before = exe.stat().st_ino
    c.configure(fail=43)
    a.marker.write_text("fail")
    a.run(code=43)
    expect(exe.stat().st_ino == before, "compiler failure overwrote old binary")

    sentinel = c.root / "work/project/sentinel"
    sentinel.parent.mkdir(parents=True)
    sentinel.write_text("owned")
    key = a.key()
    a.command([exe, "builds", "keep-self", key])
    expect(sentinel.read_text() == "owned", "publication cleaned foreign work")
    a.command([exe, "builds", "keep-self", c.root, key], code=2)
    expect(sentinel.read_text() == "owned", "invalid store argument cleaned foreign work")


def t9(c):
    a, b = c.a, Project(c, "evict")
    c.env["RAVEN_PROGRAM_STORE_MB"] = "20"
    a.run()
    key = a.key()
    old, = c.store.glob("objects/*/raven")
    b.marker.write_text("other")
    c.configure(program=str(RAVEN))
    expect(old.stat().st_size + RAVEN.stat().st_size > 20 << 20, "fixture must exceed hard bound")
    with c.module.stored(c.store, key) as content:
        expect(content is not None, "cannot hold first object")
        result = b.run()
        expect(old.exists() and "not shared:" in result.stderr, "evicted an object in use")
    (b.bin / "raven").unlink()
    b.run()
    expect(not old.exists() and a.version() == b.version() == "raven-cli 1", "eviction broke checkout copies")


def t10(c, raven=RAVEN):
    source = SCRIPT.read_bytes()
    generated = SCRIPT.with_name("build_script_body.gen.odin").read_bytes()
    expect(generated == (
        b"// Generated from support/build_raven.py. DO NOT EDIT.\n"
        b"// Regenerate: mise exec -- python scripts/generate_build_script_body.py\n"
        b"package support\n\nBUILD_SCRIPT_BODY :: `" + source + b"`\n"
    ), "embedded bootstrap source is stale")
    a = c.a
    script = a.path / "scripts/build_raven.py"
    a.command([raven, "init"])
    expect(not script.exists(), "project opted in implicitly")
    a.command([raven, "init", "--build-script"])
    reference = script.read_bytes()
    header, body = reference.split(b"\n", 1)
    prefix = b"# Written by raven init; raven init updates it. sha256 "
    expect(body == SCRIPT.read_bytes() and header == prefix + hashlib.sha256(body).hexdigest().encode(),
           "init bootstrap contents")
    expect(a.command([sys.executable, "-B", script, "--help"]).stdout, "embedded script runs")
    old = b"# older bootstrap\n"
    script.write_bytes(prefix + hashlib.sha256(old).hexdigest().encode() + b"\n" + old)
    expect("stale scripts/build_raven.py" in a.command([raven, "init", "--check"], code=1).stderr,
           "old bootstrap absent from check findings")
    a.command([raven, "init"])
    expect(script.read_bytes() == reference, "init did not update older managed script")
    a.command([raven, "init", "--check"])
    edited = reference + b"# local changes\n"
    script.write_bytes(edited)
    tracked = a.path / "quint-odin/.raven-support"
    expect(tracked.is_file(), "init setup fixture")
    result = subprocess.run([raven, "init"], cwd=a.path, env=c.env, timeout=TIMEOUT,
                            text=True, capture_output=True)
    expect(result.returncode == 1 and script.read_bytes() == edited and "refused" in result.stderr,
           "init accepted edited bootstrap")


def make_case(folder, baseline, script=SCRIPT):
    case = Case(folder, baseline, script)
    case.baseline = baseline
    return case


MUTATIONS = (
    ("C1", 'digest(path.read_bytes())] for path in paths]', '""] for path in paths]', t5, "changed source bytes were reused"),
    ("C2", '                    hit = stage_hit(store, key, private)', '                    hit = False', t3, "parallel caller compiled twice"),
    ("C3", '        if not stable or after != selected:', '        if False:', t6_compile, "published a program under stale compile key"),
    ("C4", 'witness(deps, selected, root) if key and not hit else ""', '""', t7, "external dependency was accepted"),
    ("C5", ' and digest(b"raven\\0" + content) == expected', '', t8, "damaged object was reused"),
    ("C6", '                    fcntl.flock(fd, fcntl.LOCK_SH)', '                    pass', t9, "evicted an object in use"),
    ("C8", '[str(real), digest(real.read_bytes()), version.result(), str(root)]', '[version.result(), str(root)]', t5, "changed compiler wrapper was reused"),
    ("C9", '    subprocess.run([exe, "self-link"], check=True, timeout=TIMEOUT)',
     '    subprocess.run([exe, "self-link"], check=True, timeout=TIMEOUT, env=dict(os.environ, TEST_LATE_INSTALL="1"))',
     t4, "dead caller overwrote replacement"),
    ("C10", '                        if stable and after == selected:', '                        if True:', t6_install, "installed stale Raven after self-link"),
)
ODIN_ANCHOR = 'strings.trim_prefix(line, BUILD_SCRIPT_HEADER) != string(sum[:])'


def reject(name, case, call, expected):
    try:
        call(case)
    except Rejected as error:
        expect(error.args[0] == expected, f"{name} failed at the wrong assertion", error)
    else:
        raise Rejected(f"{name} survived")


def mutant(directory, baseline, spec):
    name, old, new, case, reason = spec
    folder = directory / name
    folder.mkdir()
    script = folder / "build_raven.py"
    script.write_text(SCRIPT.read_text().replace(old, new, 1))
    if name == "C10":
        for hit in (True, False):
            reject(name, make_case(folder / str(hit), baseline, script),
                   lambda c: case(c, hit), reason)
    else:
        reject(name, make_case(folder / "case", baseline, script), case, reason)
    print(f"{name} rejected", flush=True)


def odin_control(directory, baseline):
    c = make_case(directory / "C7", baseline)
    source = c.a.source / "support/build_script.odin"
    source.write_text(source.read_text().replace(ODIN_ANCHOR, "false", 1))
    raven = c.folder / "mutant-raven"
    c.a.command([ODIN, "check", c.a.source / "cli", "-vet"])
    c.a.command([ODIN, "build", c.a.source / "cli", f"-o:{modes()[0]}", f"-out:{raven}"])
    reject("C7", c, lambda case: t10(case, raven), "init accepted edited bootstrap")
    print("C7 rejected", flush=True)


def main():
    scratch = Path(tempfile.mkdtemp(prefix="shared-binary.", dir=ROOT / ".raven")).resolve()
    print(f"Shared binary test evidence: {scratch}", flush=True)
    first = Case(scratch / "t1")
    t1(first)
    print("T1 passed", flush=True)
    cases = (t2, t3, t4, t5, t6, t7, t8, t9, t10)

    def ordinary(test):
        test(make_case(scratch / test.__name__, first.a))
        print(f"{test.__name__.upper()} passed", flush=True)

    with ThreadPoolExecutor(max_workers=3) as pool:
        list(pool.map(ordinary, cases))
    anchors = [Anchor(name, "support/build_raven.py", old) for name, old, *_ in MUTATIONS]
    anchors.append(Anchor("C7", "support/build_script.odin", ODIN_ANCHOR))

    def controls():
        with ThreadPoolExecutor(max_workers=3) as pool:
            native = pool.submit(odin_control, scratch, first.a)
            list(pool.map(lambda spec: mutant(scratch, first.a, spec), MUTATIONS))
            native.result()

    gate("test:shared-binary", 1 + len(cases), anchors, controls, root=ROOT)


if __name__ == "__main__":
    main()
