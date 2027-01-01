"""Veil CLI acceptance tests against an isolated recording Quint."""
from __future__ import annotations

import concurrent.futures
import contextlib
import fcntl
import json
import os
from pathlib import Path
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from veil_fixture import LAKE_ARGS, LAKE_DEFAULT, fake_home

ROOT = Path(__file__).resolve().parents[1]
BINARY = Path(os.environ.get("RAVEN_TEST_BINARY", ROOT / "bin/raven")).absolute()

FAKE = r'''
import json, os, runpy, signal, sys, time
from pathlib import Path

home = Path(os.environ.get("QUINT_HOME", "/nonexistent"))
cfg = json.loads((home / "fake.json").read_text()) if (home / "fake.json").exists() else json.loads(Path(os.environ["FAKE_CONFIG"]).read_text())
args = sys.argv[1:]
verb = args[0]
case = json.loads(Path(cfg["control"]).read_text())
event = {"argv": args, "env": {name: os.environ.get(name) for name in
    ("PATH", "QUINT_HOME", "ELAN_HOME", "TMPDIR", "LAKE", "LEAN_PATH", "QUINT_LEAN_DIR", "MISE_ENV",
     "FAKE_CONFIG", "ALL_PROXY", "NPM_CONFIG_REGISTRY", "NODE_EXTRA_CA_CERTS", "SSH_AUTH_SOCK", "HOME",
     "GIT_CONFIG_NOSYSTEM", "GIT_CONFIG_GLOBAL")}}
if verb == "verify" and Path(args[1]).name == "raven_check.qnt":
    event["wrapper"] = Path(args[1]).read_text()
if args == ["veil", "install"]:
    setup_lock = home / "veil/.setup.lock"
    event["setup_lock"] = setup_lock.read_text() if setup_lock.exists() else None
    event["ready_marker"] = (home / ".raven-ready").exists()
fd = os.open(cfg["log"], os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
os.write(fd, (json.dumps(event) + "\n").encode())
os.close(fd)
if (case.get("hold") and verb == case.get("hold_verb", "verify")
        and case.get("hold_cwd", os.getcwd()) == os.getcwd()):
    gate = Path(case["hold"])
    gate.with_suffix(".entered").touch()
    deadline = time.monotonic() + 20
    while not gate.exists() and time.monotonic() < deadline:
        time.sleep(0.02)
if verb == "--version":
    print(case.get("version", "0.35.1"))
    sys.exit(0)
if args == ["veil", "status"]:
    sys.exit(case.get("not_ready", 0))
if args == ["veil", "install"]:
    runpy.run_path(cfg["fixture"])["fake_dependencies"](home)
    sys.exit(5 if case.get("install_error") else 0)
if verb == "run" and Path(args[1]).name == "warm.qnt" and case.get("warm_run_error"):
    sys.exit(5)
if case.get("watch_checker") and verb == "verify":
    checker = Path(case["watch_checker"])
    if checker.stat().st_mtime < time.time() + 5 * 365 * 86400:
        sys.exit(9)
    os.utime(checker, None)
    deadline = time.monotonic() + 28
    while checker.stat().st_mtime < time.time() + 5 * 365 * 86400:
        if time.monotonic() >= deadline:
            sys.exit(9)
        time.sleep(0.05)
if verb == "verify" and case.get("signal"):
    os.kill(os.getpid(), signal.SIGTERM)
if verb == "verify" and "raw_code" in case:
    print("engine stdout")
    print("engine stderr", file=sys.stderr)
    sys.exit(case["raw_code"])
if verb == "verify" and case.get("skip_veil_output"):
    sys.exit(0)
if "--out" not in args:
    if verb == "verify":
        print("engine stdout")
        print("engine stderr", file=sys.stderr)
        sys.exit(case.get("raw_code", 0))
    sys.exit(0)
output = Path(args[args.index("--out") + 1])
print("noise on engine stdout")
if case.get(f"{verb}_error"):
    source = str(Path(args[1]).with_name("model.qnt")) if verb == "verify" else args[1]
    output.write_text(json.dumps({"errors":[{"explanation":"bad type","locs":[{"source":source,"start":{"line":2,"col":4}}]}],
                                  "message":f"error in {source}"}))
    sys.exit(1)
if verb == "compile":
    if case.get("real_compile"):
        quint = case["real_compile"]
        os.execv(quint, [quint, *args])
    compiled = json.loads(Path(cfg["compiled"]).read_text())
    names = args[args.index("--invariant") + 1].split(",")
    declarations = compiled["modules"][0]["declarations"]
    inv = declarations[-1]["expr"]["args"]
    for i, name in enumerate(names):
        decl, expr, ref = 20 + 3*i, 21 + 3*i, 22 + 3*i
        qualifier = "action" if name in case.get("action_names", []) else "val"
        declarations.insert(-1, {"id":decl,"kind":"def","qualifier":qualifier,"name":name,
                                 "expr":{"id":expr,"kind":"bool","value":True}})
        compiled["table"][str(ref)] = {"id":decl}
        if i == 0:
            inv.clear()
            declarations[2]["name"] = "unused"
        inv.append({"id":ref,"kind":"name","name":name})
    compiled["invariants"] = [",".join(names)]
    if case.get("unknown"):
        declarations[-2]["expr"] = {"id":7,"kind":"app","opcode":"zork","args":[]}
    output.write_text(json.dumps(compiled))
    sys.exit(0)
if verb == "typecheck":
    if case.get("real_compile"):
        quint = case["real_compile"]
        os.execv(quint, [quint, *args])
    compiled = json.loads(output.with_name("compiled.json").read_text())
    for module in compiled["modules"]:
        module["declarations"] = [d for d in module["declarations"] if not d["name"].startswith("q::")]
    output.write_text(json.dumps(compiled))
    sys.exit(0)
trace = [{"id":0,"kind":"app","opcode":"Rec","args":[{"kind":"str","value":"x"},{"kind":"int","value":18446744073709551615}]}]
if verb == "run":
    verdict = case.get("simulate", "ok")
    if verdict == "missing":
        sys.exit(1)
    result = {"status": verdict, "trace": trace if verdict == "violation" else []}
    if case.get("simulation_modules"):
        name = args[args.index("--invariant") + 1]
        qualifier = "action" if name in case.get("action_names", []) else "val"
        result["modules"] = [{"name": "counter", "declarations": [
            {"kind": "def", "name": name, "qualifier": qualifier, "expr": {"kind": "bool", "value": False}}
        ]}]
    output.write_text(json.dumps(result))
    if case.get("signal_after_simulation"):
        signal.signal(signal.SIGHUP, signal.SIG_DFL)
        os.kill(os.getpid(), signal.SIGHUP)
    sys.exit(0 if verdict == "ok" else 1)
if Path(args[1]).name == "warm.qnt":
    name = args[args.index("--invariant") + 1]
    if name == "safe" and case.get("bad_warm"):
        sys.exit(0)
    verdict = "ok" if name == "safe" or case.get("small_holds") else "violation"
else:
    verdict = case.get("veil", "ok")
    name = case.get("violated", "raven_inv1")
    if name == "raven_inv2" and name not in args:
        verdict = "ok"
if verdict != "missing":
    result = {"status":verdict,"exploredStates":4}
    if case.get("veil_message"):
        result["message"] = case["veil_message"]
    if verdict == "violation":
        result.update(trace=trace, violated=[name, name] if case.get("repeat_warm_name") else [name])
    output.write_text(json.dumps(result))
    if case.get("signal_after_veil"):
        signal.signal(signal.SIGHUP, signal.SIG_DFL)
        os.kill(os.getpid(), signal.SIGHUP)
sys.exit(0 if verdict == "ok" else 1)
'''


def snapshot(path: Path) -> dict:
    return {str(p.relative_to(path)): (p.is_dir(), p.stat().st_mtime_ns, p.stat().st_size)
            for p in path.rglob("*")}


def expect(result, code: int, out: str = "", err: str = "") -> None:
    assert result.returncode == code, (result.args, result.returncode, result.stdout, result.stderr)
    assert out in result.stdout and err in result.stderr, result


class Lab:
    def __init__(self, area: Path, ready: bool = True, binary: Path = BINARY):
        self.binary = binary
        self.area = area
        self.area.mkdir()
        self.root = area / "install"
        self.control = area / "control.json"
        self.log = area / "calls.jsonl"
        config = {"control": str(self.control), "log": str(self.log)}
        self.home = fake_home(self.root, config, ready=ready)
        self.fake_config = area / "fake-config.json"
        self.fake_config.write_bytes((self.home / "fake.json").read_bytes())
        self.control.write_text("{}")
        fake = area / "quint"
        fake.write_text(f"#!{sys.executable} -I\n{FAKE}")
        fake.chmod(0o755)
        self.project = self.make_project("project with spaces")
        self.env = {k:v for k,v in os.environ.items() if not k.startswith("RAVEN_")}
        self.env.update(RAVEN_VEIL_HOME=str(self.root), RAVEN_TOOL_QUINT=str(fake),
                        FAKE_CONFIG=str(self.fake_config), RAVEN_BUILD_ROOT=str(area / "builds"),
                        RAVEN_VERIFY_SLOT_DIR=str(area / "verify-slots"),
                        XDG_CONFIG_HOME=str(area / "config"), QUINT_HOME=str(area / "foreign-quint"),
                        ELAN_HOME=str(area / "foreign-elan"), LAKE="/bad/lake", LEAN_PATH="/bad/lib",
                        QUINT_LEAN_DIR="/bad/lean", MISE_ENV="bad")
        for tool in ("GIT", "CURL", "NPM", "NPX", "NODE", "UNZIP"):
            self.env["RAVEN_TOOL_" + tool] = sys.executable

    def make_project(self, name: str) -> Path:
        project = self.area / name
        project.mkdir()
        (project / "model.qnt").write_text("module counter {}\n")
        return project

    def output(self, project=None) -> Path:
        result = self.call("home", cwd=project)
        assert result.returncode == 0, result.stderr
        return Path(result.stdout.removesuffix("\n"))

    def unprepared(self) -> bool:
        slots = [self.project / ".raven", self.project / "_apalache-out", self.area / "builds"]
        return not any(os.path.lexists(slot) for slot in slots)

    def call(self, *args, cwd=None, env=None):
        return subprocess.run([self.binary, *args], cwd=cwd or self.project, env=env or self.env,
                              text=True, capture_output=True, timeout=40)

    def configure(self, **case):
        self.control.write_text(json.dumps(case))
        self.log.unlink(missing_ok=True)

    def events(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []


def missing_and_settings(area):
    lab = Lab(area, ready=False)
    before = snapshot(lab.root)
    expect(lab.call("veil", "install", "--check"), 1, "not installed", "raven veil install")
    assert before == snapshot(lab.root) and not lab.events()
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe"), 3, err="raven veil install")
    assert all(e["argv"] == ["--version"] for e in lab.events())
    assert before == snapshot(lab.root)
    lab.home.with_suffix(lab.home.suffix + ".lock").touch()
    lab.configure()
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe"), 3, err="raven veil install")
    assert [e["argv"] for e in lab.events()] == [["--version"]]
    for value in ("relative", f"{area}/has space", f"{area}/has:colon", f"{area}/has$", f"{area}/has'quote"):
        expect(lab.call("veil", "install", "--check", env=dict(lab.env, RAVEN_VEIL_HOME=value)), 2)
    for limit in ("0", "-1", "small", "2.5"):
        expect(lab.call("veil", "install", "--check", env=dict(lab.env, RAVEN_VEIL_CACHE_GB=limit)), 2)
    config = area / "config/raven/config.toml"
    config.parent.mkdir(parents=True)
    config.write_text('[veil]\ncache-gb = 8\n')
    expect(lab.call("veil", "install", "--check"), 1, "limit 8 GB")
    expect(lab.call("veil", "install", "--check", env=dict(lab.env, RAVEN_VEIL_CACHE_GB="2")), 1, "limit 2 GB")
    link_target = area / "space target"
    link_target.mkdir()
    alias = area / "link"
    alias.symlink_to(link_target)
    expect(lab.call("veil", "install", "--check", env=dict(lab.env, RAVEN_VEIL_HOME=str(alias))), 1,
           "not installed")


def unreadable_config(area):
    lab = Lab(area, ready=False)
    config = area / "config/raven/config.toml"
    config.parent.mkdir(parents=True)
    config.mkdir()
    expect(lab.call("veil", "install", "--check"), 2, err="cannot read")
    config.rmdir()
    config.symlink_to("missing.toml")
    expect(lab.call("veil", "clean"), 2, err="cannot read")
    config.unlink()
    if os.geteuid() != 0:
        config.write_text("[veil]\ncache-gb = 8\n")
        config.chmod(0)
        expect(lab.call("veil", "install", "--check"), 2, err="cannot read")


def stale_setup(area):
    lab = Lab(area, ready=False)
    setup = lab.home / "veil/.setup.lock"
    setup.parent.mkdir()
    setup.write_text(str(os.getpid()))
    expect(lab.call("veil", "install"), 0, "ready ")
    install, = (event for event in lab.events() if event["argv"] == ["veil", "install"])
    assert install["setup_lock"] is None, install


def invalid_verify_settings(area):
    lab = Lab(area)
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe",
                    env=dict(lab.env, RAVEN_VEIL_HOME="relative")), 2, err="must be absolute")
    assert lab.unprepared()
    assert not lab.events()


def damaged_installation(area):
    lab = Lab(area)
    expect(lab.call("veil", "install", "--check"), 0, "ready ")
    git = lab.home / "tools/git"
    git.unlink(missing_ok=True)
    expect(lab.call("veil", "install", "--check"), 1, "not installed", "git")
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe"), 3, err="git")
    git.symlink_to("/usr/bin/true")
    lab.configure(veil="failure", veil_message="error: external command 'git' exited with code 1")
    result = lab.call("quint", "verify", "model.qnt", "--invariant", "safe")
    expect(result, 3, err="set RAVEN_TOOL_GIT")
    assert "--backend tlc" not in result.stderr
    lab.configure()
    lean = lab.home / "veil/elan/toolchains/leanprover--lean4---v4.35.0/bin/lean"
    lean.unlink()
    expect(lab.call("veil", "install", "--check"), 1, "not installed", "cannot run lean")
    lean.symlink_to("/usr/bin/true")
    (lab.home / "veil/workspace-0123456789abcdef/.lake/packages/veil").rmdir()
    expect(lab.call("veil", "install", "--check"), 1, "not installed", "packages are incomplete")


def lean_build_policy(area):
    lab = Lab(area)
    lakefile = lab.home / "veil/workspace-0123456789abcdef/lakefile.lean"
    stamp = lab.home / ".raven-ready"
    cache = lakefile.parent / ".lake/quint_checkers/0011001100110011"
    cache.mkdir(parents=True)
    (cache / "checker").touch()
    lakefile.write_text(LAKE_DEFAULT)
    stamp.write_text("0.35.1")
    before = snapshot(lab.home)
    expect(lab.call("veil", "install", "--check"), 1, "not installed", "build settings are outdated")
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe"), 3, err="raven veil install")
    assert snapshot(lab.home) == before
    expect(lab.call("veil", "install"), 0, "ready ")
    assert lakefile.read_text() == LAKE_ARGS and not cache.exists()
    assert stamp.read_text() == "0.35.1\n" + LAKE_ARGS
    expect(lab.call("veil", "install", "--check"), 0, "ready ")
    lakefile.write_text(LAKE_DEFAULT)
    expect(lab.call("veil", "install", "--check"), 1, "not installed", "build settings are outdated")

    expect(lab.call("veil", "install"), 0, "ready ")
    lab.configure(veil="failure", veil_message="Veil could not build a model checker for the spec:\n"
                  "Lean: error: maximum recursion depth has been reached")
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe"), 3,
           err="Lean's recursion limit while elaborating the Veil module; break up deeply nested expressions")


def install_failure(area):
    lab = Lab(area, ready=False)
    lab.configure(install_error=True)
    expect(lab.call("veil", "install"), 1)
    assert not (lab.home / ".raven-ready").exists()
    assert all(event["argv"][0] not in ("verify", "run") for event in lab.events())
    lab.configure(warm_run_error=True)
    expect(lab.call("veil", "install"), 1, err="warming Quint's Rust evaluator failed")
    assert any(event["argv"][0] == "run" for event in lab.events())
    assert all(event["argv"][0] != "verify" for event in lab.events())
    assert not (lab.home / ".raven-ready").exists()
    lab.configure(repeat_warm_name=True)
    expect(lab.call("veil", "install"), 1, err="Veil installation self-check small failed")
    assert not (lab.home / ".raven-ready").exists()


def simulator_output(area):
    lab = Lab(area)
    args = ("quint", "refute", "model.qnt", "safe")
    lab.configure(simulate="violation")
    expect(lab.call(*args), 0, "violated safe: simulator")
    run, = (event["argv"] for event in lab.events() if event["argv"][0] == "run")
    out = Path(run[run.index("--out") + 1])
    assert out.parent.name.startswith("veil.") and not out.exists()
    lab.configure(simulate="missing")
    expect(lab.call(*args), 3, err="no verdict")
    prior = signal.signal(signal.SIGHUP, signal.SIG_IGN)
    try:
        lab.configure(simulate="violation", signal_after_simulation=True)
        result = lab.call(*args)
        expect(result, 3, err=f"quint run exit {128 + signal.SIGHUP}")
        assert not result.stdout
        lab.configure(veil="violation", signal_after_veil=True)
        result = lab.call("quint", "verify", "model.qnt", "--invariant", "safe")
        expect(result, 3, err=f"quint verify exit {128 + signal.SIGHUP}")
        assert not result.stdout
    finally:
        signal.signal(signal.SIGHUP, prior)


def opaque_guard(area):
    lab = Lab(area)
    spec = lab.project / "model.qnt"
    spec.write_text("""module model {
  var n: int
  var flag: bool
  action init = all { n' = 0, flag' = false }
  action guardA = all { n > 0, flag' = flag }
  action step = all { guardA, n' = 1 / n }
  val safe = n >= 0
}
""")
    quint = shutil.which("quint")
    assert quint is not None
    lab.configure(real_compile=quint, veil="violation", violated="raven_defined")
    result = lab.call("quint", "verify", "model.qnt", "--invariant", "safe")
    expect(result, 3, err="move guards from guardA")
    assert not result.stdout


def install_and_clean(area):
    lab = Lab(area, ready=False)
    (lab.home / "veil").mkdir()
    setup_lock = lab.home / "veil/.setup.lock"
    with subprocess.Popen([sys.executable, "-c", "pass"]) as child:
        assert child.wait() == 0
        dead_pid = str(child.pid)
    for lock, expected in ((dead_pid, None), ("", None)):
        setup_lock.write_text(lock)
        lab.configure(bad_warm=True)
        expect(lab.call("veil", "install"), 1, err="self-check safe failed")
        install, = (e for e in lab.events() if e["argv"] == ["veil", "install"])
        assert install["setup_lock"] == expected, install
        assert not (lab.home / ".raven-ready").exists()
        assert setup_lock.exists() == (expected is not None)
    lab.configure(small_holds=True)
    expect(lab.call("veil", "install"), 1, err="self-check small failed")
    assert not (lab.home / ".raven-ready").exists()
    lab.configure()
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        installs = list(pool.map(lambda _: lab.call("veil", "install"), range(4)))
    for result in installs:
        expect(result, 0, "ready ")
    assert [e["argv"] for e in lab.events()].count(["veil", "install"]) == 1
    assert lab.unprepared()
    before = snapshot(lab.root)
    expect(lab.call("veil", "install", "--check"), 0, "ready ")
    assert before == snapshot(lab.root)
    elan = lab.home / "veil/elan/bin/elan"
    elan.unlink()
    expect(lab.call("veil", "install", "--check"), 1, "not installed")
    elan.symlink_to("/usr/bin/true")
    lab.configure(not_ready=1)
    expect(lab.call("veil", "install"), 1, err="did not become ready")
    installed, = (e for e in lab.events() if e["argv"] == ["veil", "install"])
    assert not installed["ready_marker"] and not (lab.home / ".raven-ready").exists()
    lab.configure()
    expect(lab.call("veil", "install"), 0, "ready ")
    gate = area / "gate"
    lab.configure(hold=str(gate))
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        verify = pool.submit(lab.call, "quint", "verify", "model.qnt", "--invariant", "safe")
        deadline = time.monotonic() + 10
        while not gate.with_suffix(".entered").exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        try:
            assert gate.with_suffix(".entered").exists(), lab.events()
            clean = pool.submit(lab.call, "veil", "clean", "--all")
            time.sleep(0.15)
            assert not clean.done() and (lab.home / ".raven-ready").exists()
        finally:
            gate.touch()
        expect(verify.result(), 0, "holds safe: veil")
        expect(clean.result(), 0, "removed Veil installation", "waiting for another")
    expect(lab.call("veil", "clean", "--all"), 0)
    # Recreate the ownership witness and workspace left after the ready marker
    # is removed, then the empty directory left after tools/ is removed.
    lab.configure()
    lab.home.mkdir()
    (lab.home / "fake.json").write_bytes(lab.fake_config.read_bytes())
    expect(lab.call("veil", "install"), 0, "ready ")
    workspace = lab.home / "veil/workspace-0123456789abcdef"
    workspace.mkdir(exist_ok=True)
    (workspace / ".quint-built").touch()
    assert (lab.home / "tools").is_dir()
    (lab.home / ".raven-ready").unlink()
    for interrupted in ("workspace", "empty"):
        if interrupted == "empty":
            lab.home.mkdir()
        before = snapshot(lab.root)
        expect(lab.call("veil", "install", "--check"), 1, "not installed", "raven veil install")
        assert snapshot(lab.root) == before
        expect(lab.call("veil", "clean", "--all"), 0, "removed Veil installation")
        assert not lab.home.exists()
    lab.home.mkdir()
    (lab.home / "foreign").touch()
    expect(lab.call("veil", "clean", "--all"), 1, err="unrecognized")


def ready_install_with_reader(area):
    lab = Lab(area)
    lock = lab.home.with_suffix(lab.home.suffix + ".lock")
    with concurrent.futures.ThreadPoolExecutor(1) as pool, lock.open("rb") as lease:
        fcntl.flock(lease, fcntl.LOCK_SH)
        result = pool.submit(lab.call, "veil", "install").result(timeout=10)
        expect(result, 0, "ready ")
        assert not result.stderr, result.stderr
        assert [e["argv"] for e in lab.events()] == [["--version"], ["veil", "status"]]


def repair_rechecks_exclusively(area):
    lab = Lab(area)
    marker = lab.home / ".raven-ready"
    stamp = marker.read_text()
    marker.write_text("stale\n")
    lock = lab.home.with_suffix(lab.home.suffix + ".lock")
    with contextlib.ExitStack() as processes, lock.open("rb") as lease:
        fcntl.flock(lease, fcntl.LOCK_SH)
        repairs = [processes.enter_context(subprocess.Popen(
            [lab.binary, "veil", "install"], cwd=lab.project, env=lab.env,
            text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)) for _ in range(2)]
        for repair in repairs:
            assert select.select([repair.stderr], [], [], 10)[0], lab.events()
            assert "waiting for another raven veil command" in repair.stderr.readline()
        assert marker.read_text() == "stale\n"
        assert [e["argv"] for e in lab.events()].count(["veil", "status"]) == 2
        fcntl.flock(lease, fcntl.LOCK_UN)
        for repair in repairs:
            out, err = repair.communicate(timeout=40)
            expect(subprocess.CompletedProcess(repair.args, repair.returncode, out, err), 0, "ready ")
    assert marker.read_text() == stamp
    assert [e["argv"] for e in lab.events()].count(["veil", "install"]) == 1


def clean_during_first_install(area):
    lab = Lab(area, ready=False)
    # Stage the fake's configuration until it is needed by the isolated children.
    staged = lab.home.rename(area / "staged-home")
    empty = area / "empty"
    expect(lab.call("veil", "clean", "--all", env=dict(lab.env, RAVEN_VEIL_HOME=str(empty))), 0)
    assert not empty.exists()

    gate = area / "version-gate"
    lab.configure(hold=str(gate), hold_verb="--version")
    with concurrent.futures.ThreadPoolExecutor(1) as pool:
        install = pool.submit(lab.call, "veil", "install")
        clean = None
        try:
            entered = gate.with_suffix(".entered")
            deadline = time.monotonic() + 10
            while not entered.exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            assert entered.exists() and not lab.home.exists(), lab.events()
            assert (lab.root / f"{lab.home.name}.lock").is_file()
            clean = subprocess.Popen([BINARY, "veil", "clean", "--all"], cwd=lab.project, env=lab.env,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            assert select.select([clean.stderr], [], [], 5)[0], "clean did not report waiting"
            waiting = clean.stderr.readline()
            assert "waiting for another raven veil command" in waiting, (waiting, clean.poll())
            assert clean.poll() is None and not lab.home.exists()
        finally:
            staged.rename(lab.home)
            gate.touch()
            if clean is not None:
                try:
                    out, err = clean.communicate(timeout=40)
                except subprocess.TimeoutExpired:
                    clean.kill()
                    clean.communicate()
                    raise
        expect(install.result(), 0, "ready ")
        expect(subprocess.CompletedProcess(clean.args, clean.returncode, out, err),
               0, "removed Veil installation")
    assert not lab.home.exists()


def interrupted_clean(area):
    lab = Lab(area)
    tools = lab.home / "tools"
    tools.mkdir(exist_ok=True)
    workspaces = [lab.home / "veil" / f"workspace-{i:016x}" for i in range(2)]
    stamps = [workspace / ".quint-built" for workspace in workspaces]
    bulk = [workspace / "large-checker" for workspace in workspaces]
    for stamp, cache in zip(stamps, bulk, strict=True):
        cache.mkdir(parents=True)
        stamp.touch()
        for i in range(4096):
            (cache / f"{i:04x}").touch()
    with subprocess.Popen([lab.binary, "veil", "clean", "--all"], cwd=lab.project, env=lab.env,
                          text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as clean:
        try:
            deadline = time.monotonic() + 10
            marker = lab.home / ".raven-ready"
            # The cache is large enough to stop clean after readiness is
            # withdrawn, while the ownership witness is still necessary.
            while (marker.exists() or any(p.exists() for p in stamps)) and tools.exists() and time.monotonic() < deadline:
                time.sleep(0.001)
            clean.send_signal(signal.SIGSTOP)
            assert not marker.exists() and not any(p.exists() for p in stamps)
            assert tools.is_dir() and all(p.is_dir() for p in bulk)
        finally:
            clean.kill()
            out, err = clean.communicate(timeout=10)
        assert clean.returncode == -signal.SIGKILL, (out, err)
    expect(lab.call("veil", "install", "--check"), 1, "not installed")
    expect(lab.call("veil", "clean", "--all"), 0, "removed Veil installation")
    assert not lab.home.exists()


def quint_diagnostics(area):
    lab = Lab(area)
    lab.configure(version="0.34.0")
    verify_args = ("quint", "verify", "model.qnt", "--invariant", "safe")
    missing = {k: v for k, v in lab.env.items() if k != "RAVEN_TOOL_QUINT"}
    missing["PATH"] = str(area / "empty-path")
    for env, message in ((lab.env, 'Veil requires Quint 0.35.1 (found "0.34.0")'),
                         (missing, "cannot find quint on PATH")):
        verify = lab.call(*verify_args, env=env)
        expect(verify, 3, err=f"raven: no verdict: {message}")
        assert not verify.stdout
        install = lab.call("veil", "install", env=env)
        expect(install, 1, err=f"raven: {message}")
        assert not install.stdout and "no verdict:" not in install.stderr
    lab.configure(version="0.34.0", simulate="violation")
    expect(lab.call("quint", "refute", "model.qnt", "safe"), 3, err="Veil requires Quint 0.35.1")
    assert [e["argv"] for e in lab.events()] == [["--version"]]


def source_diagnostics(area):
    lab = Lab(area)
    project = lab.make_project('project "with quotes"')
    original = project.resolve() / "model.qnt"
    refute_args = ("quint", "refute", "model.qnt", "safe")
    verify_args = ("quint", "verify", "model.qnt", "--invariant", "safe")
    failures = []
    for args, case in (
        (refute_args, {"run_error": True}),
        (verify_args, {"compile_error": True}),
        (verify_args, {"typecheck_error": True}),
        (verify_args, {"verify_error": True}),
        (refute_args, {"simulate": "violation", "compile_error": True}),
        (refute_args, {"simulate": "violation", "typecheck_error": True}),
    ):
        lab.configure(**case)
        result = lab.call(*args, cwd=project)
        expect(result, 3)
        lines = result.stderr.splitlines()
        if (result.stdout or f"{original}:3:5: bad type" not in lines
                or f"raven: no verdict: error in {original}" not in lines
                or "/veil." in result.stderr):
            failures.append((args, case, result.stdout, result.stderr))
    assert not failures, failures


def refute_settings(area):
    lab = Lab(area)
    config = area / "config/raven/config.toml"
    config.parent.mkdir(parents=True)
    cases = (
        ("RAVEN_VEIL_HOME", "relative", "Veil home must be absolute"),
        ("RAVEN_VEIL_CACHE_GB", "0", "Veil cache limit must be a positive integer"),
        ("config.toml", '[veil]\nhome = "relative/path"\n', "Veil home must be absolute"),
    )
    failures = []
    for key, value, diagnostic in cases:
        env = dict(lab.env)
        if key == "config.toml":
            config.write_text(value)
            del env["RAVEN_VEIL_HOME"]
        else:
            env[key] = value
        lab.configure(simulate="violation")
        result = lab.call("quint", "refute", "model.qnt", "safe", env=env)
        calls = [event["argv"] for event in lab.events()]
        prepared = not lab.unprepared()
        if (result.returncode != 2 or result.stdout or calls or prepared
                or diagnostic not in result.stderr or len(result.stderr.splitlines()) != 1):
            failures.append((key, result.returncode, result.stdout, result.stderr, calls, prepared))
    assert not failures, failures


def refute_options(area):
    lab = Lab(area)
    args = ("quint", "refute", "model.qnt", "safe")
    invalid = [("--max-steps", "8"), ("--seed", "1", "--seed=2")]
    for flag in ("--seed", "--sim-samples", "--sim-steps"):
        invalid.extend(((flag,), (flag, "-1"), (f"{flag}=-1",), (f"{flag}=",),
                        (flag, "1.5"), (flag, "1e3"), (flag, "0x10"), (flag, "1_000")))
    invalid.append(("--seed", "18446744073709551616"))
    for flag in ("--sim-samples", "--sim-steps"):
        invalid.extend(((flag, "0"), (flag, "9007199254740992"), (flag, "1", f"{flag}=2")))
    for opts in invalid:
        result = lab.call(*args, *opts)
        expect(result, 2, err=opts[0].split("=")[0])
        assert not result.stdout and not lab.events() and lab.unprepared(), opts

    controls = {"--seed": "777", "--max-samples": "13", "--max-steps": "7"}
    opts = ("--seed", "777", "--sim-samples=13", "--sim-steps", "7")
    for outcome, code, line in (("violation", 0, "violated safe: simulator, 1 state, seed 777"),
                                ("ok", 1, "holds safe: veil"), ("missing", 3, "")):
        lab.configure(simulate=outcome)
        result = lab.call(*args, *opts)
        expect(result, code, line, "seed 777, 13 samples, 7 steps")
        events = [e["argv"] for e in lab.events()]
        run, = (argv for argv in events if argv[0] == "run")
        assert all(run[run.index(flag) + 1] == value for flag, value in controls.items()), run
        verifies = [argv for argv in events if argv[0] == "verify"]
        if outcome == "ok":
            verify, = verifies
            assert "no violation in 13 samples" in result.stderr
            assert not set(controls).intersection(verify), verify
        else:
            assert not verifies
        if outcome == "missing":
            assert not result.stdout and "no verdict" in result.stderr
    for seed in ("0", "18446744073709551615"):
        lab.configure(simulate="violation")
        expect(lab.call(*args, f"--seed={seed}"), 0, f"seed {seed}", "20000 samples, 60 steps")
        run, = (e["argv"] for e in lab.events() if e["argv"][0] == "run")
        assert run[run.index("--seed") + 1] == seed


def refute(area):
    lab = Lab(area, ready=False)
    opts = ["--main", "counter", "--init=init", "--step", "step"]
    lab.configure(simulate="violation")
    expect(lab.call("quint", "refute", "model.qnt", "safe", *opts), 0,
           "violated safe: simulator, 1 state, seed 42", "20000 samples, 60 steps, 4 threads")
    version, run, compile, typecheck = lab.events()
    assert version["argv"] == ["--version"] and run["argv"][-6:] == [
        "--main", "counter", "--init", "init", "--step", "step"]
    assert compile["argv"][:2] == ["compile", run["argv"][1]]
    assert typecheck["argv"][:2] == ["typecheck", run["argv"][1]]
    for flag, value in (("--seed", "42"), ("--max-samples", "20000"), ("--max-steps", "60")):
        assert run["argv"][run["argv"].index(flag) + 1] == value
    for name, code, verbs in (("safe", 0, ["--version", "run"]),
                              ("badAction", 3, ["--version", "run", "compile", "typecheck"])):
        lab.configure(simulate="violation", simulation_modules=True, action_names=["badAction"])
        result = lab.call("quint", "refute", "model.qnt", name, *opts)
        if code == 0:
            expect(result, 0, "violated safe: simulator")
        else:
            expect(result, 3, err="expected a named definition")
            assert result.stdout == ""
        assert [entry["argv"][0] for entry in lab.events()] == verbs, lab.events()
    fake_home(lab.root, {"control": str(lab.control), "log": str(lab.log)})
    for outcome, code, line in [("violation", 0, "violated safe: veil"), ("ok", 1, "holds safe: veil"),
                                ("failure", 3, ""), ("missing", 3, "")]:
        lab.configure(veil=outcome)
        result = lab.call("quint", "refute", "model.qnt", "safe")
        expect(result, code, line, "which proves nothing")
        assert (not result.stdout) == (code == 3)
    lab.configure(signal=True)
    expect(lab.call("quint", "refute", "model.qnt", "safe"), 3, err="no verdict")
    lab.configure(simulate="error")
    result = lab.call("quint", "refute", "model.qnt", "safe")
    expect(result, 3, err="no verdict")
    version, run = lab.events()
    assert version["argv"] == ["--version"] and run["env"]["QUINT_HOME"] == str(lab.home)
    assert result.stdout == ""


def verify(area):
    lab = Lab(area)
    result = lab.call("quint", "verify", "model.qnt", "--invariant", "safe")
    expect(result, 0, "holds safe: veil, 4 states", "engine veil (default)")
    assert result.stdout == "holds safe: veil, 4 states\n"
    first = lab.events()
    assert [e["argv"][0] for e in first] == ["--version", "veil", "compile", "typecheck", "verify"]
    for event in first[1:]:
        env = event["env"]
        assert env["QUINT_HOME"] == str(lab.home) and env["ELAN_HOME"] == str(lab.home / "veil/elan")
        assert env["PATH"] == f"{lab.home}/tools:{lab.home}/veil/elan/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        assert Path(env["TMPDIR"]).is_absolute()
        assert all(env[name] is None for name in ("LAKE", "LEAN_PATH", "QUINT_LEAN_DIR", "MISE_ENV", "FAKE_CONFIG"))
    second = lab.make_project("another project")
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe", cwd=second), 0)
    assert first[-1]["wrapper"] == lab.events()[-1]["wrapper"]
    lab.configure(compile_error=True)
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe"), 3, err="model.qnt:3:5: bad type")
    assert len(lab.events()) == 3
    lab.configure(unknown=True)
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe"), 3, err="operator zork in safe")
    assert len(lab.events()) == 4
    lab.configure(veil="violation", violated="raven_defined")
    result = lab.call("quint", "verify", "model.qnt", "--invariant", "safe")
    expect(result, 3, err="undefined value")
    assert result.stdout == ""
    lab.configure(raw_code=17)
    for args, engine in [
        (["--backend", "tlc", "--out", "output.json"], "tlc"),
        (["--backend=apalache", "--temporal", "t"], "apalache"),
        (["--backend=veil", "--temporal", "t"], "veil"),
        (["--max-steps=8"], "apalache"),
    ]:
        result = lab.call("quint", "verify", "model.qnt", *args)
        expect(result, 17, "engine stdout\n", f"engine {engine}")
        assert result.stderr.endswith("engine stderr\n")
        given = lab.events()[-1]["argv"]
        assert given[:2] == ["verify", "model.qnt"]
        assert given[2:2+len(args)] == args
        if engine == "veil":
            status, child = lab.events()[-2:]
            assert status["argv"] == ["veil", "status"]
            for event in (status, child):
                env = event["env"]
                assert env["QUINT_HOME"] == str(lab.home)
                assert env["ELAN_HOME"] == str(lab.home / "veil/elan")
                assert env["PATH"] == f"{lab.home}/tools:{lab.home}/veil/elan/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                assert all(env[name] is None for name in ("LAKE", "LEAN_PATH", "QUINT_LEAN_DIR", "MISE_ENV"))
    for args in (["--out", "output.json"], ["--max-steps=0"], ["--backend"], ["--backend=java"]):
        expect(lab.call("quint", "verify", "model.qnt", *args), 2)


def verify_results(area):
    lab = Lab(area)
    args = ("quint", "verify", "model.qnt", "--invariant", "safe")
    for names, reported, original in ((args, "raven_inv1", "safe"),
                                      (args[:-1] + ("safe,other",), "raven_inv2", "other")):
        lab.configure(veil="violation", violated=reported)
        result = lab.call(*names)
        expect(result, 1)
        assert result.stdout == f"[State 0]\nx = 18446744073709551615\nviolated {original}: veil, 1 state\n"

    lab.configure()
    expect(lab.call(*args), 0)
    verify = lab.events()[-1]["argv"]
    out = Path(verify[verify.index("--out") + 1])
    # A failed child must not be able to reuse a prior result in a fixed location.
    (lab.output() / "veil.json").write_text('{"status":"ok","exploredStates":4}')
    lab.configure(skip_veil_output=True)
    result = lab.call(*args)
    expect(result, 3, err="no verdict")
    assert not result.stdout
    assert out.parent.name.startswith("veil.") and not out.exists()

    lab.configure()
    with open(os.devnull, "rb") as unwritable:
        result = subprocess.run([lab.binary, *args], cwd=lab.project, env=lab.env,
                                stdout=unwritable, stderr=subprocess.PIPE, text=True, timeout=40)
    assert result.returncode == 3, result


def snapshot_boundary(area):
    lab = Lab(area)
    spec = lab.project / "model.qnt"
    (lab.project / "lib.qnt").write_text("module lib {}\n")
    library = str(lab.project.resolve() / "lib")
    for path in (library, "../" * 64 + library.lstrip("/")):
        spec.write_text(f'module counter {{ import lib.* from "{path}" }}\n')
        for args in (("verify", "model.qnt", "--invariant", "safe"), ("refute", "model.qnt", "safe")):
            lab.configure()
            result = lab.call("quint", *args)
            expect(result, 3, err="cannot snapshot Quint import")
            assert not result.stdout
            assert [event["argv"] for event in lab.events()] in ([["--version"]], [["--version"], ["veil", "status"]])


def setup_failure(area):
    lab = Lab(area)
    (lab.project / ".raven").symlink_to(area / "elsewhere")
    for args in (("verify", "model.qnt", "--invariant", "safe"), ("refute", "model.qnt", "safe")):
        result = lab.call("quint", *args)
        expect(result, 3, err="no verdict:")
        assert not result.stdout and not lab.events()


def inactive_mise(area):
    lab = Lab(area, ready=False)
    shims = area / "shims"
    shims.mkdir()
    mise = shims / "mise"
    mise.write_text(f"#!{sys.executable}\nraise SystemExit(1)\n")
    mise.chmod(0o755)
    for name in ("quint", "npm"):
        (shims / name).symlink_to(mise.name)
    verify_env = dict(lab.env, PATH=str(shims))
    del verify_env["RAVEN_TOOL_QUINT"]
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe", env=verify_env),
           3, err="mise shim")
    install_env = dict(lab.env, PATH=str(shims), RAVEN_TOOL_NPM=str(shims / "npm"))
    expect(lab.call("veil", "install", env=install_env), 1, err="RAVEN_TOOL_NPM")
    assert not (lab.home / "tools").exists()
    mise.write_text(f"#!{sys.executable}\nimport sys\n"
                    "print('mise ERROR config is not trusted; run mise trust', file=sys.stderr)\n"
                    "print('extra details', file=sys.stderr)\nraise SystemExit(1)\n")
    result = lab.call("quint", "verify", "model.qnt", "--invariant", "safe", env=verify_env)
    expect(result, 3, err="mise ERROR config is not trusted; run mise trust")
    assert "extra details" not in result.stderr and "run mise use" not in result.stderr


def install_outside_project(area):
    lab = Lab(area, ready=False)
    shims, held = area / "shims", area / "held"
    shims.mkdir()
    held.mkdir()
    mise = shims / "mise"
    mise.write_text(f"#!{sys.executable}\nimport sys\n"
                    f"if sys.argv[1:] == ['where', 'github:quint-co/quint@0.35.1']: print({str(held)!r})\n"
                    "else: raise SystemExit('mise ERROR quint is not active')\n")
    mise.chmod(0o755)
    (shims / "quint").symlink_to(mise.name)
    env = dict(lab.env, PATH=str(shims))
    fake = Path(env.pop("RAVEN_TOOL_QUINT"))
    # Without the pinned version the message about the shim stays.
    expect(lab.call("veil", "install", env=env), 1, err="mise shim")
    (held / "quint").symlink_to(fake)
    expect(lab.call("veil", "install", env=env), 0, "ready ")
    expect(lab.call("veil", "install", "--check", env=env), 0, "ready ")
    # A check still needs the Quint of its project, and an override is never replaced.
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe", env=env), 3, err="mise shim")
    expect(lab.call("veil", "install", env=dict(env, RAVEN_TOOL_QUINT=str(shims / "quint"))), 1, err="mise shim")


def install_script_npm(area):
    lab = Lab(area, ready=False)
    # The npm of a mise Node finds its files from the path it was started by.
    node = area / "it's a node" / "bin"
    node.mkdir(parents=True)
    npm = node / "npm"
    npm.write_text('#!/bin/sh\n[ "$#" = 1 ] && [ "$1" = --version ] || exit 9\nexec "$(dirname "$0")/../bin/real"\n')
    (node / "real").write_text("#!/bin/sh\nexit 0\n")
    for tool in (npm, node / "real"):
        tool.chmod(0o755)
    (node / "npx").symlink_to("npm")
    env = dict(lab.env, RAVEN_TOOL_NPM=str(npm), RAVEN_TOOL_NPX=str(node / "npx"))
    expect(lab.call("veil", "install", env=env), 0, "ready ")


def install_repair_hint(area):
    lab = Lab(area, ready=False)
    lab.configure(bad_warm=True)
    expect(lab.call("veil", "install"), 1,
           err="Veil installation self-check safe failed; run: raven veil clean --all, then raven veil install")
    assert not (lab.home / ".raven-ready").exists()


def install_preflight(area):
    lab = Lab(area, ready=False)
    bad = area / "npm"
    bad.write_text(f"#!{sys.executable}\nraise SystemExit(127)\n")
    bad.chmod(0o755)
    bad_env = dict(lab.env, RAVEN_TOOL_NPM=str(bad))
    expect(lab.call("veil", "install", env=bad_env), 1, err="npm cannot run")
    assert not any(event["argv"] == ["veil", "install"] for event in lab.events())
    lab.configure()
    caller_home = area / "caller-home"
    caller_home.mkdir()
    (caller_home / ".gitconfig").write_text('[url "ssh://git@localhost:9/"]\ninsteadOf = https://github.com/\n')
    (caller_home / ".npmrc").write_text('registry=http://localhost:9/\n')
    env = dict(lab.env, HOME=str(caller_home), GIT_CONFIG_GLOBAL=str(caller_home / ".gitconfig"),
               ALL_PROXY="http://proxy.invalid", NPM_CONFIG_REGISTRY="https://example.invalid",
               NODE_EXTRA_CA_CERTS="/certs/local.pem", SSH_AUTH_SOCK="/unrelated")
    expect(lab.call("veil", "install", env=env), 0)
    install, = (e for e in lab.events() if e["argv"] == ["veil", "install"])
    for name in ("ALL_PROXY", "NPM_CONFIG_REGISTRY", "NODE_EXTRA_CA_CERTS"):
        assert install["env"][name] == env[name]
    assert install["env"]["SSH_AUTH_SOCK"] is None
    assert install["env"]["HOME"] == str(lab.home / "user-home")
    assert install["env"]["GIT_CONFIG_NOSYSTEM"] == "1"
    assert install["env"]["GIT_CONFIG_GLOBAL"] is None
    assert all(e["env"]["ALL_PROXY"] is None for e in lab.events() if e["argv"][0] == "verify")


def inventory(area):
    lab = Lab(area)
    (lab.project / "model.qnt").write_text('module counter { import queue.* from "./queue" }\n')
    (lab.project / "queue.qnt").write_text("module queue { var x: int action init = x' = 0 action step = x' = x invariant safe = x == 0 }\n")
    entry = {"verify":["safe"],"refute":["never"],
             "engine":{"name":"apalache","max_steps":8,"reason":"bounded experiment"}}
    config = lab.project / "raven.json"
    config.write_text(json.dumps({"version":1,"models":{"model.qnt":entry}}))
    before = snapshot(lab.project)
    result = lab.call("verify", "--list", "model.qnt")
    expect(result, 0, "simulate 1000x60")
    assert "safe: apalache, 8 steps, needs Java: bounded experiment" in result.stdout
    assert "never: simulator, then veil" in result.stdout and "; 1 needs Java" in result.stdout
    # Identifying a tool for the reuse of passed results is all that --list may ask of it.
    assert all(e["argv"] == ["--version"] for e in lab.events()) and before == snapshot(lab.project), lab.events()
    lab.configure(simulate="violation")
    expect(lab.call("verify", "model.qnt"), 0)
    checks = [e["argv"] for e in lab.events() if e["argv"][:2] == ["verify", "model.qnt"]]
    assert len(checks) == 1, lab.events()
    checked, = checks
    assert "--backend" in checked and checked[checked.index("--backend") + 1] == "apalache", checked
    assert "--max-steps" in checked and checked[checked.index("--max-steps") + 1] == "8", checked
    lab.configure()
    for fields, error in [
        ({"verify":[]}, "non-empty list"), ({"verify":["--backend","tlc"]}, "not an invariant name"),
        ({"verify":["safe","safe"]}, "duplicate invariant"),
        ({"verify":["safe"], "refute":["safe"]}, "in both verify and refute"),
        ({"engine":{"name":"veil","reason":"test"}}, "requires verify"),
        ({"verify":["safe"], "engine":{"name":"apalache","reason":"test"}}, "requires engine.max_steps"),
        ({"verify":["safe"], "engine":{"name":"tlc","reason":"test","max_steps":2}}, "requires apalache"),
        ({"verify":["safe"], "engine":{"name":"veil","reason":" "}}, "reason must be non-empty"),
    ]:
        config.write_text(json.dumps({"version":1,"models":{"model.qnt":fields}}))
        expect(lab.call("verify", "--list", "model.qnt"), 2, err=error)
        assert not lab.events()


def cache(area):
    lab = Lab(area)
    lake = lab.home / "veil/workspace-0123456789abcdef/.lake"
    cache = lake / "quint_checkers"
    older, newer = cache / "0011001100110011", cache / "0022002200220022"
    for path, age in ((older, time.time() - 3600), (newer, 0)):
        path.mkdir(parents=True)
        with (path / "checker").open("wb") as sparse:
            sparse.truncate(600_000_000)
        last_used = time.time() - age
        os.utime(path, (last_used, last_used))
    temporary = cache / "installing-older"
    temporary.mkdir()
    os.utime(temporary, (time.time()-7200,)*2)
    young = cache / "installing-young"
    young.mkdir()
    lab.configure(watch_checker=str(newer))
    env = dict(lab.env, RAVEN_VEIL_CACHE_GB="1")
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe", env=env), 0, "holds safe: veil")
    assert newer.exists() and newer.stat().st_mtime > time.time() + 5 * 365 * 86400
    assert not older.exists() and not temporary.exists() and young.exists()
    expect(lab.call("veil", "install", "--check", env=env), 0, "1 checkers")
    invalid = cache / "0033003300330033"
    invalid.write_text("not a checker")
    target = area / "sentinel"
    target.mkdir()
    (target / "keep").touch()
    for name in ("0044004400440044", "installing-link"):
        (cache / name).symlink_to(target, target_is_directory=True)
    expect(lab.call("veil", "install", "--check", env=env), 0, "3 checkers")
    expect(lab.call("veil", "clean"), 0, "removed Veil checkers")
    assert not any(cache.iterdir()) and (lab.home / ".raven-ready").exists()
    assert (target / "keep").exists()


def clean_proof_cache(area):
    lab = Lab(area)
    workspace = lab.home / "veil/workspace-0123456789abcdef"
    for parent in ("Quint", ".lake/build/lib/lean/Quint", ".lake/build/ir/Quint"):
        (workspace / parent / "Cache").mkdir(parents=True)
    expect(lab.call("veil", "clean"), 0)
    assert not list(workspace.rglob("Cache"))

    foreign = area / "foreign"
    sentinels = [foreign / path / "Cache/keep" for path in ("Quint", "build/lib/lean/Quint", "build/ir/Quint")]
    for sentinel in sentinels:
        sentinel.parent.mkdir(parents=True)
        sentinel.touch()
    for path, target in (("Quint", "Quint"), (".lake/build", "build")):
        (workspace / path).rename(workspace / f"{path}.real")
        (workspace / path).symlink_to(foreign / target, target_is_directory=True)
    expect(lab.call("veil", "clean"), 0)
    assert all(sentinel.exists() for sentinel in sentinels)


def unreadable_cache(area):
    if os.geteuid() == 0:
        return
    lab = Lab(area)
    workspace = lab.home / "veil/workspace-0123456789abcdef"
    cache = workspace / ".lake/quint_checkers/0123456789abcdef/nested"
    leftovers = workspace / ".lake/model_checkers"
    for directory in (leftovers, cache):
        directory.mkdir(parents=True)
        (directory / "keep").touch()
        directory.chmod(0)
        try:
            result = lab.call("veil", "clean")
            expect(result, 1, err=f"cannot inspect Veil directory {directory}")
            assert not result.stdout and "permission denied" in result.stderr.lower(), result
            result = lab.call("quint", "verify", "model.qnt", "--invariant", "safe")
            expect(result, 0, "holds safe: veil", "warning: cannot inspect Veil directory")
            assert str(directory) in result.stderr and "permission denied" in result.stderr.lower(), result
        finally:
            directory.chmod(0o755)
    expect(lab.call("veil", "clean"), 0)


def lock_entry_types(area):
    lab = Lab(area)
    lock = lab.root / f"{lab.home.name}.lock"
    lock.unlink()
    target = area / "foreign-lock"
    target.touch()
    lock.symlink_to(target)
    args = ("quint", "verify", "model.qnt", "--invariant", "safe")
    expect(lab.call(*args), 3, err="cannot lock")
    lock.unlink()
    os.mkfifo(lock)
    expect(lab.call(*args), 3, err="cannot lock")
    lock.unlink()
    lock.mkdir()
    expect(lab.call(*args), 3, err="cannot lock")
    assert target.is_file()
    assert all(event["argv"] == ["--version"] for event in lab.events())


def clean_without_parking_space(area):
    if os.geteuid() == 0:
        return
    lab = Lab(area)
    lake = lab.home / "veil/workspace-0123456789abcdef/.lake"
    checker = lake / "quint_checkers/0011001100110011"
    checker.mkdir(parents=True)
    (checker / "checker").touch()
    # Writing a new parking entry is unavailable, but the cache is writable.
    lake.chmod(0o555)
    try:
        expect(lab.call("veil", "clean"), 0, "removed Veil checkers")
        assert not checker.exists()
    finally:
        lake.chmod(0o755)


def ancient_cache_date(area):
    lab = Lab(area)
    checker = lab.home / "veil/workspace-0123456789abcdef/.lake/quint_checkers/0011001100110011"
    checker.mkdir(parents=True)
    with (checker / "checker").open("wb") as binary:
        binary.truncate(1_100_000_000)
    os.utime(checker, (3600, 3600))
    args = ("quint", "verify", "model.qnt", "--invariant", "safe")
    for _ in range(4):
        expect(lab.call(*args), 0)
    assert checker.stat().st_mtime < time.time() + 7 * 365 * 86400
    expect(lab.call(*args, env=dict(lab.env, RAVEN_VEIL_CACHE_GB="1")), 0)
    assert not checker.exists()


def limit_respects_shared_runs(area):
    lab = Lab(area)
    blocked = lab.make_project("held")
    gate = area / "gate"
    cache = lab.home / "veil/workspace-0123456789abcdef/.lake/quint_checkers"
    cache.mkdir(parents=True)
    for name in ("0011001100110011", "0022002200220022"):
        entry = cache / name
        entry.mkdir()
        with (entry / "checker").open("wb") as checker:
            checker.truncate(600_000_000)
        os.utime(entry, (time.time() - 7200,) * 2)
    env = dict(lab.env, RAVEN_VEIL_CACHE_GB="1")
    lab.configure(hold=str(gate), hold_cwd=str(blocked.resolve()))
    args = ("quint", "verify", "model.qnt", "--invariant", "safe")
    with concurrent.futures.ThreadPoolExecutor(1) as pool:
        held = pool.submit(lab.call, *args, cwd=blocked, env=env)
        try:
            deadline = time.monotonic() + 10
            while not gate.with_suffix(".entered").exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            assert gate.with_suffix(".entered").exists(), lab.events()
            expect(lab.call(*args, env=env), 0, "holds safe: veil")
            assert len(list(cache.iterdir())) == 2, "pruning ran while a verifier held a shared lock"
        finally:
            gate.touch()
        expect(held.result(), 0)
    assert len(list(cache.iterdir())) == 1


def interrupted_runs(area):
    lab = Lab(area)
    expect(lab.call("builds", "prepare"), 0)
    old = lab.output() / "veil.1234567890"
    old.mkdir()
    (old / "src").symlink_to(lab.project, target_is_directory=True)
    os.utime(old, (time.time() - 7200,) * 2)
    active = old.with_name("veil.0987654321")
    active.mkdir()
    foreign = old.with_name("veil.notes")
    foreign.mkdir()
    os.utime(foreign, (time.time() - 7200,) * 2)
    fresh = old.with_name("veil.1234567891")
    fresh.mkdir()
    with (active / ".run.lock").open("w") as lease:
        fcntl.flock(lease, fcntl.LOCK_EX)
        os.utime(active, (time.time() - 7200,) * 2)
        expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe"), 0)
        assert active.exists()
    expect(lab.call("quint", "verify", "model.qnt", "--invariant", "safe"), 0)
    assert not old.exists()
    assert fresh.exists()
    assert not active.exists() and foreign.exists() and (lab.project / "model.qnt").is_file()


def test_selection(area):
    for selectors in (("unknown_case",), ("refute_settings", "unknown_case", "other_unknown")):
        result = subprocess.run([sys.executable, "-B", __file__, *selectors],
                                text=True, capture_output=True, timeout=40)
        expect(result, 2, err="unknown Veil CLI test")
        assert not result.stdout, result
        assert all(name in result.stderr for name in selectors if "unknown" in name), result


def main():
    cases = (missing_and_settings, unreadable_config, stale_setup, invalid_verify_settings, damaged_installation, lean_build_policy,
             install_failure, simulator_output, opaque_guard, install_and_clean, ready_install_with_reader, repair_rechecks_exclusively, clean_during_first_install,
             interrupted_clean, quint_diagnostics, source_diagnostics, refute_settings, refute_options, refute, verify, setup_failure,
             verify_results, snapshot_boundary, inactive_mise, install_outside_project, install_script_npm, install_repair_hint, install_preflight, inventory,
             cache, clean_proof_cache, unreadable_cache, lock_entry_types, clean_without_parking_space, ancient_cache_date,
             limit_respects_shared_runs, interrupted_runs, test_selection)
    names = set(sys.argv[1:])
    unknown = names.difference(case.__name__ for case in cases)
    if unknown:
        print(f"unknown Veil CLI test selector(s): {', '.join(sorted(unknown))}", file=sys.stderr)
        return 2
    selected = [case for case in cases if not names or case.__name__ in names]
    assert selected
    with (tempfile.TemporaryDirectory(prefix="veil cli ", dir=os.environ.get("RAVEN_RUN_DIR", ROOT / ".raven")) as scratch,
          tempfile.TemporaryDirectory(prefix="raven-veil-link-", dir="/tmp") as alias):
        root = Path(alias) / "fixtures"
        root.symlink_to(scratch, target_is_directory=True)
        for case in selected:
            case(root / case.__name__)
            print(f"{case.__name__}: passed", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
