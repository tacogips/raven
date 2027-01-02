"""Cross-worktree pass reuse and the shared-store invariants."""

from concurrent.futures import ThreadPoolExecutor, as_completed
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time

from init_run import Failed, computed_output
from _port_base_common import veil_home
from verify_reuse import (
    ALL, BUILD_REPLAYS, LEAN, MODEL_M, P, Q, REPLAY_MODEL, REPLAY_TRACE,
    Lab, RAVEN, ROOT, TIMEOUT, command, expect, mutation_tree, native_build,
    real_environment, real_tool, replace, require, shown, write,
)
from fault_controls import Anchor, gate

LOCAL = BUILD_REPLAYS
SHARED = ALL - LOCAL
PASSES = ROOT / "specs/shared_passes.qnt"
PRUNE = ROOT / "specs/shared_prune.qnt"
VERIFY = ("verify", "--jobs", "2")
RECORD = "[0-9a-f]" * 64


def git(lab, *args, cwd=None):
    return command(["git", "-c", "core.hooksPath=" + os.devnull, *args],
                   cwd or lab.project, lab.env, lab.directory)


def commit(lab):
    git(lab, "add", "-A")
    git(lab, "-c", "user.name=Raven", "-c", "user.email=raven@example.invalid",
        "commit", "-qm", "test fixture")


def worktree(lab, name="second checkout with a much longer name"):
    target = lab.directory / name
    git(lab, "worktree", "add", "-q", "--detach", target)
    return target


def fixture(directory, binary, prepare=None):
    lab = Lab(directory, binary)
    lab.setup()
    if prepare:
        prepare(lab)
    git(lab, "init", "-q")
    commit(lab)
    return lab, worktree(lab)


def verify(lab, cwd, *args, env=None, expected=0):
    return command([lab.binary, *VERIFY, *args], cwd, lab.env | (env or {}),
                   lab.directory, expected)


def check_list(result, ran, reused, origin=None):
    got_run, got_reused = set(), set()
    for line in result.stdout.splitlines():
        if line.startswith("would run    "):
            got_run.add(line.removeprefix("would run    ").split(": ", 1)[0])
        if line.startswith("would reuse  "):
            label = line.removeprefix("would reuse  ")
            if origin:
                suffix = f" (passed in {origin.resolve()})"
                require(label.endswith(suffix), f"missing pass origin\n{shown(result)}")
                label = label.removesuffix(suffix)
            got_reused.add(label)
    require((got_run, got_reused) == (ran, reused),
            f"unexpected listing, wanted {ran}, {reused}\n{shown(result)}")


def snapshot(path):
    return {p.relative_to(path): (p.stat().st_mtime_ns, p.stat().st_ctime_ns,
                                  p.read_bytes() if p.is_file() else None)
            for p in path.rglob("*")}


def shared_store(lab):
    stores = list((Path(lab.env["RAVEN_BUILD_ROOT"]) / "shared").glob("*/v1"))
    require(len(stores) == 1, f"expected one shared store, found {stores}")
    return stores[0]


def part_record(lab, label):
    for path in shared_store(lab).glob(RECORD):
        if f"\npart {label}\n" in path.read_text():
            return path
    raise AssertionError(f"missing shared record for {label}")


def t1(directory, binary):
    lab, b = fixture(directory, binary)
    c = worktree(lab, "third worktree")
    alias = directory / "link to third"
    alias.symlink_to(c, target_is_directory=True)
    build_root = Path(lab.env["RAVEN_BUILD_ROOT"])
    build_root.mkdir()
    before = snapshot(build_root)
    check_list(verify(lab, b, "--list"), ALL, set())
    require(snapshot(build_root) == before, "cold --list wrote output")
    expect(lab.run(), ALL, set())
    before = snapshot(build_root)
    check_list(verify(lab, b, "--list"), LOCAL, SHARED, lab.project)
    require(snapshot(build_root) == before, "warm --list wrote output")
    for checkout in (b, alias):
        lab.log.unlink(missing_ok=True)
        expect(verify(lab, checkout), LOCAL, SHARED)
        calls = [json.loads(line) for line in lab.log.read_text().splitlines()]
        require(all(call["args"] == ["--version"] for call in calls if call["tool"] in {"lean", "quint"}),
                f"reused parts invoked Lean or Quint: {calls}")
        expect(verify(lab, checkout), set(), ALL)
    expect(lab.run(), set(), ALL)


def t2(directory, binary, focus=None):
    from project_verify import COPIED
    directory.mkdir()
    lab = Lab(directory / "fixture", binary)
    lab.env = real_environment(directory) | {"GIT_CEILING_DIRECTORIES": str(directory),
                                              "RAVEN_VEIL_HOME": veil_home(),
                                              "RAVEN_LEAN_AUDIT_DIR": str(directory / "lean-audit")}
    lab.env["RAVEN_VERIFY_SLOTS"] = "4"
    git(lab, "init", "-q")
    for item in COPIED:
        if "tab_focus" in item or "TabFocus" in item:
            continue
        source, target = ROOT / item, lab.project / item
        if source.is_dir():
            shutil.copytree(source, target)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
    write(lab.project / ".gitignore", ".raven\n_apalache-out\n")
    write(lab.project / "proofs/L.lean", "def sharedNumber : Nat := 1\n")
    write(lab.project / "proofs/P.lean", "import proofs.L\ntheorem checkNumber : sharedNumber = 1 := rfl\n")
    write(lab.project / "specs/m.qnt", "module m {\n var x: int\n action init = x' = 0\n"
          " action step = x' = if (x < 3) x + 1 else x\n val safe = x >= 0\n val never3 = x != 3\n}\n")
    lab.config(lambda config: config.update(
        models={"specs/m.qnt": {"verify": ["safe"], "refute": ["never3"], "samples": 10, "steps": 10}},
        replays={"replay": {"models": ["specs/counter.qnt"], "inputs": []},
                 "examples/kv_lease": {"models": ["specs/kv_lease.qnt"], "inputs": []},
                 "examples/gate_controller/replay": {"models": ["specs/gate_controller_spec.qnt"], "inputs": []}},
    ))
    command([binary, "init"], lab.project, lab.env, lab.directory)
    git(lab, "add", "-f", "quint-odin")
    commit(lab)
    b = worktree(lab)
    if focus:
        selection = {
            "check": "specs/m.qnt",
            "extraction-vectors": "specs/extracted/gate_controller.qnt",
            "needs": "proofs/GateControllerProofs.lean",
        }[focus]
        verify(lab, lab.project, selection)
        listed = verify(lab, b, "--list", selection)
        if focus == "needs":
            require("its pass stays with its checkout: it needs extraction " in listed.stdout,
                    "missing dependency locality reason")
        else:
            expected = {"check specs/m.qnt"} if focus == "check" else {
                "extraction specs/extracted/gate_controller.qnt", "vectors specs/extracted/gate_controller.qnt"}
            actual = set(re.findall(r"^would run    (.+?): ", listed.stdout, re.M))
            require(expected <= actual, f"unexpected listing\n{shown(listed)}")
        return
    baseline = verify(lab, lab.project)
    all_parts = set(re.findall(r"^ok +(.+?) \([0-9.]+ s\)$", baseline.stdout, re.M))
    kinds = {label.split()[0] for label in all_parts}
    require({"setup", "codegen", "extraction", "vectors", "bindings", "proof", "definitions",
             "model", "check", "refute", "build", "replay"} == kinds, shown(baseline))
    ran = {label for label in all_parts if label.split()[0] in
           {"setup", "extraction", "vectors", "check", "build", "replay"}}
    # A part that imports an extracted model or module inherits its locality.
    ran |= {label for label in all_parts if label.startswith((
        "codegen examples/gate_controller/", "codegen examples/tab_focus/",
        "model specs/gate_controller_spec", "model specs/tab_focus_spec",
        "model specs/extracted/", "proof proofs/GateControllerProofs",
        "proof proofs/TabFocusProofs",
    ))}
    listed = verify(lab, b, "--list")
    check_list(listed, ran, all_parts - ran, lab.project)
    require("its pass stays with its checkout: it needs extraction " in listed.stdout, "missing dependency locality reason")
    expect(verify(lab, b), ran, all_parts - ran)
    write(b / "proofs/P.lean", (b / "proofs/P.lean").read_text() + "-- edit importer\n")
    result = verify(lab, b, "proofs/L.lean", "proofs/P.lean", env={"RAVEN_KEEP_TEST_SCRATCH": "1"})
    expect(result, P, LEAN - P - Q)
    output = computed_output(b, lab.env["RAVEN_BUILD_ROOT"])
    logs = list(output.glob("verify.*/*-proof/log.txt"))
    require(any("verified import: proofs/L.lean" in path.read_text() for path in logs), shown(result))


def t3(directory, binary):
    lab, b = fixture(directory, binary)
    expect(lab.run(), ALL, set())
    expect(verify(lab, b), LOCAL, SHARED)
    cases = (
        ("specs/base.qnt", {"model specs/base.qnt"} | MODEL_M | REPLAY_MODEL | {"build r"}),
        ("specs/m.qnt", MODEL_M | REPLAY_MODEL),
        ("specs/other.qnt", {"model specs/other.qnt"}),
        ("proofs/L.lean", LEAN - Q),
        ("proofs/P.lean", P), ("proofs/Q.lean", Q),
        ("r/saved.itf.json", REPLAY_TRACE),
        ("r/table.txt", LOCAL), ("vendor/v/v.odin", LOCAL), ("vendor/v/libv.a", LOCAL),
    )
    for name, changed in cases:
        path = b / name
        original = path.read_bytes()
        extra = b"\n-- edit\n" if path.suffix == ".lean" else b"\n// edit\n"
        path.write_bytes(original + (b" " if path.suffix == ".json" else extra))
        expect(verify(lab, b), changed, ALL - changed)
        expect(lab.run(), set(), ALL)
        path.write_bytes(original)
    for options, changed in (
        ({"LEAN_NAT_MAX_SIZE": "100000"}, LEAN),
        ({"QUINT_RETRY_NONDET_SMALLER_THAN": "1"}, (SHARED - LEAN) | REPLAY_MODEL),
        ({"RAVEN_ODIN_FLAGS": "-define:BASE=1"}, LOCAL),
    ):
        expect(verify(lab, b, env=options), changed, ALL - changed)
    config = b / "raven.json"
    data = json.loads(config.read_text())
    data["models"] = {"specs/other.qnt": {"seed": 79}}
    write(config, json.dumps(data))
    changed = {"model specs/other.qnt"}
    expect(verify(lab, b), changed, ALL - changed)
    config.write_bytes((lab.project / "raven.json").read_bytes())
    all_models = SHARED - LEAN
    for tool, changed in (("lean", LEAN), ("quint", all_models | REPLAY_MODEL), ("odin", LOCAL)):
        for path in (lab.control / f"{tool}.version", Path(lab.env[f"RAVEN_TOOL_{tool.upper()}"])):
            old = path.read_text()
            write(path, old + "\n# edit\n")
            expect(verify(lab, b), changed, ALL - changed)
            write(path, old)
    expect(verify(lab, b, "--fresh"), ALL, set())


def t4(directory, binary):
    directory.mkdir()
    lab = Lab(directory / "fixture", binary)
    git(lab, "init", "-q")
    arch = "arm64" if platform.machine() in ("arm64", "aarch64") else "x64"
    target = f"quint-0.35.1-{platform.system().lower()}-{arch}"
    # Veil requires a path without spaces. TMPDIR supplies a private root for this fixture.
    with tempfile.TemporaryDirectory(prefix="raven-veil-lock.") as plain:
        root = Path(plain) / "veil"
        home = root / target
        workspace = home / "veil/workspace-0123456789abcdef"
        (workspace / "Quint").mkdir(parents=True)
        for name in (".quint-built", "lakefile.lean", "lake-manifest.json", "lean-toolchain", "Quint.lean"):
            write(workspace / name, "fixture\n")
        write(home / ".raven-ready", "fixture\n")
        lock = root / (target + ".lock")
        lock.touch()
        evaluator_root = Path(os.environ.get("QUINT_HOME") or Path.home() / ".quint")
        evaluators = list(evaluator_root.glob("rust-evaluator-*/quint_evaluator"))
        require(bool(evaluators), f"missing real Rust evaluator in {evaluator_root}")
        for evaluator in evaluators:
            (home / evaluator.parent.name).mkdir()
            shutil.copy2(evaluator, home / evaluator.parent.name)
        (home / "user-home").mkdir()
        plain_path = Path(plain).resolve()
        if platform.system() == "Darwin" and " " in str(plain_path):
            stat = plain_path.stat()
            plain_path = Path(f"/.vol/{stat.st_dev}/{stat.st_ino}")
        lab.env.update(RAVEN_TOOL_QUINT=str(real_tool("quint")), QUINT_HOME=str(evaluator_root),
                       RAVEN_VEIL_HOME=str(plain_path / "veil"))
        write(lab.project / "m.qnt", "module m {\n var x: int\n action init = x' = 0\n"
              " action step = x' = x + 1\n val never3 = x != 3\n}\n")
        lab.config(lambda config: config.update(models={"m.qnt": {"refute": ["never3"]}}))
        commit(lab)
        b = worktree(lab)
        expect(lab.run(), {"model m.qnt", "refute m.qnt"}, set())
        lock.unlink()
        for path in (lab.project, b):
            result = verify(lab, path, "--list")
            require("would run    refute m.qnt:" in result.stdout, shown(result))
        lock.touch()
        for path in (lab.project, b):
            result = verify(lab, path, "--list")
            require("would reuse  refute m.qnt" in result.stdout, shown(result))


def t5(directory, binary):
    from project_verify import model

    def prepare(lab):
        # Keep the parent of the outside import stable across the first capture.
        Path(lab.env["RAVEN_VERIFY_SLOT_DIR"]).mkdir()
        write(lab.project / "proofs/Q.lean", "import Std\ntheorem q : True := by native_decide\n")
        write(lab.project / "proofs/P.lean", "theorem p : True := by native_decide\n")
        write(lab.directory / "external.qnt", model("external"))
        (lab.project / "specs/base.qnt").unlink()
        (lab.project / "specs/base.qnt").symlink_to(lab.directory / "external.qnt")
        write(lab.project / "specs/other.qnt", model("other", '  import external.* from "../../external"\n'))

    lab, b = fixture(directory, binary, prepare)
    first = lab.run()
    parts = set(re.findall(r"^ok +(.+?) \([0-9.]+ s\)$", first.stdout, re.M))
    expect(lab.run(), set(), parts)
    local = LOCAL | Q | {"model specs/m.qnt", "model specs/other.qnt"} | (parts & {"model specs/base.qnt"})
    result = verify(lab, b, "--list")
    for reason in ("is behind a symbolic link", "is outside the project", "runs Lean code that can name its file"):
        require(reason in result.stdout, f"missing locality reason: {reason}\n{shown(result)}")
    check_list(result, local, parts - local, lab.project)
    expect(verify(lab, b), local, parts-local)


def t6(directory, binary):
    lab, b = fixture(directory, binary)
    expect(lab.run(), ALL, set())
    clone = directory / "clone"
    git(lab, "clone", "-q", "--local", lab.project, clone)
    expect(verify(lab, clone), ALL, set())
    inherited_git = {"GIT_DIR": str(clone / ".git")}
    check_list(verify(lab, b, "--list", env=inherited_git), LOCAL, SHARED, lab.project)
    expect(verify(lab, b, env=inherited_git), LOCAL, SHARED)
    nested = lab.project / "nested"
    plain = directory / "no git"
    legacy = directory / "legacy checkout"
    for path in (nested, plain, legacy):
        shutil.copytree(b, path, ignore=shutil.ignore_patterns(".git", ".raven", "_apalache-out"))
    expect(verify(lab, nested), ALL, set())
    expect(verify(lab, plain), ALL, set())
    git(lab, "init", "-q", cwd=legacy)
    (legacy / ".raven").mkdir()
    expect(verify(lab, legacy, env={"RAVEN_BUILD_ROOT": "", "HOME": str(directory / "home"),
                                    "XDG_CONFIG_HOME": str(directory / "empty-config")}), ALL, set())
    require(not (legacy / "shared").exists(), "shared store created next to the checkout store")


@contextmanager
def child(lab, cwd, *args):
    with tempfile.NamedTemporaryFile(dir=lab.directory, prefix="child-", suffix=".log", mode="w+", delete=False) as log:
        argv = [str(lab.binary), *VERIFY, *args]
        log.write(f"{argv!r}\n")
        log.flush()
        with subprocess.Popen(argv, cwd=cwd, env=lab.env, stdout=log, stderr=subprocess.STDOUT) as process:
            try:
                yield process, Path(log.name)
            finally:
                (lab.control / "release").touch()
                try:
                    process.wait(timeout=TIMEOUT)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=TIMEOUT)
                    raise
                finally:
                    log.write(f"\nExit status: {process.returncode}\n")
                    log.flush()


def wait_for(predicate, description, processes=()):
    deadline = time.monotonic() + TIMEOUT
    while not predicate():
        require(all(p.poll() is None for p in processes), f"process exited before {description}")
        require(time.monotonic() < deadline, f"timed out waiting for {description}")
        time.sleep(.01)


def t7(directory, binary):
    lab, b = fixture(directory, binary)
    hold, release = lab.control / "hold", lab.control / "release"
    hold.touch()
    with child(lab, lab.project) as (a, a_log), child(lab, b) as (second, b_log):
        wait_for(lambda: len(list(lab.control.glob("inside.*"))) == 2, "both proofs", (a, second))
        release.touch()
        for process, log in ((a, a_log), (second, b_log)):
            require(process.wait(timeout=TIMEOUT) == 0, log.read_text())
    expect(lab.run(), set(), ALL)
    expect(verify(lab, b), set(), ALL)
    for marker in lab.control.glob("inside.*"):
        marker.unlink()
    release.unlink()
    q = b / "proofs/Q.lean"
    new = q.read_text() + "-- alternate key\n"
    write(q, new)
    with child(lab, b, "proofs/Q.lean") as (process, log):
        wait_for(lambda: list(lab.control.glob("inside.*")), "edited proof", (process,))
        write(q, new + "-- transient edit\n")
        write(q, new)
        release.touch()
        require(process.wait(timeout=TIMEOUT) == 0, log.read_text())
    check_list(verify(lab, b, "--list", "proofs/Q.lean"), Q, set())
    for marker in lab.control.glob("inside.*"):
        marker.unlink()
    release.unlink()
    with child(lab, b, "proofs/Q.lean") as (process, log):
        wait_for(lambda: list(lab.control.glob("inside.*")), "proof before crash", (process,))
        process.kill()
        require(process.wait(timeout=TIMEOUT) < 0, log.read_text())
        release.touch()
    hold.unlink()
    expect(lab.run(), set(), ALL)
    q.write_bytes((lab.project / "proofs/Q.lean").read_bytes())
    expect(verify(lab, b), set(), ALL)


def t8(directory, binary):
    lab, a = fixture(directory, binary)
    b = lab.project
    expect(verify(lab, a), ALL, set())
    store = shared_store(lab)
    git(lab, "worktree", "remove", a)
    expect(verify(lab, b), LOCAL, SHARED)
    record = part_record(lab, next(iter(Q)))
    record.write_bytes(b"damaged")
    expect(verify(lab, b), Q, ALL-Q)
    for i, path in enumerate((store, store.parent, store.parent.parent)):
        target = directory / f"protected-{i}"
        path.rename(target)
        path.symlink_to(target, target_is_directory=True)
        try:
            before = snapshot(target)
            out = verify(lab, b, "--fresh")
            expect(out, ALL, set())
            require(out.stdout.count("is not a private directory") == 1,
                    f"unsafe shared directory was accepted: {path}\n{shown(out)}")
            require(snapshot(target) == before, f"followed a shared store link: {path}")
        finally:
            path.unlink()
            target.rename(path)
        path.chmod(0o777)
        try:
            before = snapshot(path)
            out = verify(lab, b, "--fresh")
            expect(out, ALL, set())
            require(out.stdout.count("is not a private directory") == 1,
                    f"unsafe shared directory was accepted: {path}\n{shown(out)}")
            require(snapshot(path) == before, f"used a writable shared store: {path}")
        finally:
            path.chmod(0o700)
    store.chmod(0o500)
    try:
        out = verify(lab, b, "--fresh")
        expect(out, ALL, set())
        require("cannot store passes in" in out.stdout, shown(out))
    finally:
        store.chmod(0o700)


def t9(directory, binary):
    lab, b = fixture(directory, binary)
    expect(lab.run(), ALL, set())
    store = shared_store(lab)
    shutil.rmtree(store / "objects")
    expect(verify(lab, b), LOCAL | MODEL_M, SHARED - MODEL_M)
    c = worktree(lab, "third checkout")
    bundle, = (store / "objects").glob("*/traces")
    bundle.chmod(0o700)
    data = bundle.read_bytes()
    bundle.write_bytes(data[:-1] + bytes([data[-1] ^ 1]))
    bundle.chmod(0o500)
    expect(verify(lab, c), LOCAL | MODEL_M, SHARED - MODEL_M)
    # The evaluator emits the checkout path in an otherwise valid extra trace field.
    quint = Path(lab.env["RAVEN_TOOL_QUINT"])
    injected = """
if name == "quint" and "--out-itf" in args and Path(args[1]).name == "m.qnt":
    import glob
    pattern = args[args.index("--out-itf") + 1]
    def attach_checkout():
        for path in glob.glob(pattern.replace("{seq}", "*").replace("{test}", "*")):
            trace = Path(path)
            value = json.loads(trace.read_text())
            value.setdefault("#meta", {})["fixture"] = os.getcwd()
            trace.write_text(json.dumps(value))
    atexit.register(attach_checkout)
"""
    write(quint, quint.read_text().replace("if name == \"odin\" and", injected + "\nif name == \"odin\" and", 1))
    expect(lab.run("--fresh"), ALL, set())
    entries = [r.read_text() for r in store.glob(RECORD)]
    model_records = [entry for entry in entries if "\npart model specs/m.qnt\n" in entry]
    require(len(model_records) == 2 and sum("\nprogram " in r for r in model_records) == 1,
            "stored a path-bearing product")
    d = worktree(lab, "fourth checkout")
    expect(verify(lab, d), LOCAL | MODEL_M, SHARED - MODEL_M)


def t10(directory, binary, replay):
    import fcntl

    lab, b = fixture(directory, binary)
    expect(lab.run(), ALL, set())
    store = shared_store(lab)
    old = time.time() - 30*86400
    live = time.time() - 86400
    proof = part_record(lab, next(iter(Q)))
    os.utime(proof, (old, old))
    lab.log.unlink()
    with (store / "locks/store").open("rb+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        with child(lab, b, "proofs/Q.lean") as (process, log):
            try:
                wait_for(lab.log.exists, "capture reached the Lean tool", (process,))
                time.sleep(.3)
                require(process.poll() is None and proof.stat().st_mtime <= old + 1,
                        "shared lookup bypassed the store lock")
            finally:
                fcntl.flock(lock, fcntl.LOCK_UN)
            require(process.wait(timeout=TIMEOUT) == 0, log.read_text())
    require(proof.stat().st_mtime > live, "reuse did not refresh the record")
    recent = set()
    for i in range(4210):
        key = hashlib.sha256(f"seed {i}".encode()).hexdigest()
        path = store / key
        body = f"raven-verify-record 1\nresult passed\nkey {key}\npart fixture\nat 1\n".encode()
        path.write_bytes(body + b"sum " + hashlib.sha256(body).hexdigest().encode() + b"\n")
        stamp = live if i >= 4200 else old
        os.utime(path, (stamp, stamp))
        if i >= 4200:
            recent.add(path)
    write(b / "proofs/Q.lean", (b / "proofs/Q.lean").read_text() + "-- prune trigger\n")
    expect(verify(lab, b, "proofs/Q.lean"), Q, set())
    keys = set(store.glob(RECORD))
    require(len(keys) == 3072 and recent | {proof} <= keys, "prune removed a live record or missed the bound")
    probe_store = directory / "prune-probe"
    (probe_store / "locks").mkdir(parents=True)
    probe = next(path for path in keys if path not in recent and path != proof and path.stat().st_mtime < live)
    probe = Path(shutil.copy2(probe, probe_store / probe.name))
    live_probe = Path(shutil.copy2(next(iter(recent)), probe_store))
    (probe_store / "locks/store").touch()
    with (probe_store / "locks/store").open("rb+") as lock, (directory / "prune.log").open("w") as log:
        fcntl.flock(lock, fcntl.LOCK_EX)
        with subprocess.Popen([replay, "--prune", probe_store], stdout=log, stderr=subprocess.STDOUT) as prune:
            try:
                wait_for(lambda: "pruning" in Path(log.name).read_text(), "prune entry", (prune,))
                time.sleep(.5)
                require(prune.poll() is None and probe.exists(), "prune bypassed the store lock")
            finally:
                fcntl.flock(lock, fcntl.LOCK_UN)
                try:
                    status = prune.wait(timeout=TIMEOUT)
                except subprocess.TimeoutExpired:
                    prune.kill()
                    status = prune.wait(timeout=TIMEOUT)
                    raise
                finally:
                    log.write(f"\nExit status: {prune.returncode}\n")
            require(status == 0 and not probe.exists(), "prune did not remove the old record after unlocking")
            require(live_probe.exists(), "prune removed a live record")


def t11(directory, binary):
    from build_reuse import Project, b15

    directory.mkdir()
    b15(Project(directory, binary))


def run_models(directory, replay, *, binary=RAVEN):
    directory.mkdir()
    env = dict(os.environ, RAVEN_RUN_DIR=str(directory), RAVEN_QUINT_KEEP_ALL="1")
    quint = real_tool("quint")
    for spec, controls in ((PASSES, ("neverAcross", "neverBoth", "neverOrphan")),
                           (PRUNE, ("neverPruned", "neverRepublished"))):
        result = command([binary, "quint", "verify", spec, "--invariant", "safe"], ROOT, env, directory)
        require("holds safe: veil," in result.stdout, shown(result))
        print(result.stdout.strip(), flush=True)
        for prop in controls:
            result = command([binary, "quint", "refute", spec, prop], ROOT, env, directory)
            require(f"violated {prop}:" in result.stdout, shown(result))
    command([quint, "run", PASSES, "--backend", "rust", "--invariant", "safe", "--max-samples", "300",
             "--max-steps", "45", "--n-traces", "160", "--seed", "42", "--verbosity", "1",
             "--out-itf", directory / "random-{seq}.itf.json"], ROOT, env, directory)
    command([quint, "test", PASSES, "--backend", "rust", "--seed", "42",
             "--out-itf", directory / "fixed-{test}.itf.json"], ROOT, env, directory)
    traces = sorted(directory.glob("*.itf.json"))
    require(len(traces) == 164, f"wanted 164 trace files, got {len(traces)}")
    command([replay, *traces], ROOT, env, directory)


def t12(directory, binary, replay):
    run_models(directory, replay, binary=binary)


CASES = (t2, t11, t12, t1, t3, t4, t5, t6, t7, t8, t9, t10)
EDITS = (
    ("key", t1, "cli/verify_reuse.odin", "state.root if is_local else state.project", "state.root", "unexpected listing"),
    ("kinds", t1, "cli/verify_shared.odin", "case .Setup, .Tool, .Extraction, .Build, .Check, .Vectors, .Replay:\n\t\treturn true",
     "case .Setup, .Tool, .Extraction, .Build, .Check, .Vectors, .Replay:\n\t\treturn false", "unexpected listing"),
    ("check", t2, "cli/verify_shared.odin",
     "case .Setup, .Tool, .Extraction, .Build, .Check, .Vectors, .Replay:\n\t\treturn true",
     "case .Check: return false\n\tcase .Setup, .Tool, .Extraction, .Build, .Vectors, .Replay: return true",
     "unexpected listing"),
    ("extraction-vectors", t2, "cli/verify_shared.odin",
     "case .Setup, .Tool, .Extraction, .Build, .Check, .Vectors, .Replay:\n\t\treturn true",
     "case .Extraction, .Vectors: return false\n\tcase .Setup, .Tool, .Build, .Check, .Replay: return true",
     "unexpected listing"),
    ("list", t1, "cli/verify.odin", "make_verify_reuse(project.plan, project.config.time, out, fresh, read_only = true)",
     "make_verify_reuse(project.plan, project.config.time, out, fresh, read_only = false)", "cold --list wrote output"),
    ("contents", t3, "reuse/capture.odin", 'cat(c, "file:", path), item.digest, item.witness',
     'cat(c, "file:", path), rule.Digest{}, item.witness', "expected"),
    ("veil-lock", t4, "cli/verify_reuse.odin", 'reuse.add_value(c, "veil-lock", lock)',
     '_ = lock', "would reuse"),
    ("link", t5, "reuse/capture.odin", 'if item.linked && c.local == ""',
     'if false && item.linked && c.local == ""', "missing locality reason: is behind a symbolic link"),
    ("outside", t5, "reuse/capture.odin", 'if path[start:i] == ".."',
     'if false && path[start:i] == ".."', "missing locality reason: is outside the project"),
    ("lean-location", t5, "reuse/capture.odin", '&& c.lean_toolchain &&',
     '&& false && c.lean_toolchain &&', "missing locality reason: runs Lean code that can name its file"),
    ("needs", t2, "cli/verify_reuse.odin", 'if !is_local && c.local == "" && choices[need].is_local',
     'if false && !is_local && c.local == "" && choices[need].is_local', "missing dependency locality reason"),
    ("repository", t6, "cli/verify_shared.odin", 'strings.concatenate({canonical, "\\x00", prefix, "\\x00"})',
     'strings.concatenate({canonical[:0], "\\x00", prefix, "\\x00"})', "expected"),
    ("prefix", t6, "cli/verify_shared.odin", 'strings.concatenate({canonical, "\\x00", prefix, "\\x00"})',
     'strings.concatenate({canonical, "\\x00", prefix[:0], "\\x00"})', "expected"),
    ("git-environment", t6, "cli/verify_shared.odin", 'if name == "GIT_DIR" || name == "GIT_WORK_TREE" || name == "GIT_COMMON_DIR"',
     'if false && (name == "GIT_DIR" || name == "GIT_WORK_TREE" || name == "GIT_COMMON_DIR")', "missing pass origin"),
    ("recapture", t7, "cli/verify_reuse.odin", 'if !rule.may_store(outcome, before, choices[index].before) {return}',
     'if !rule.may_store(outcome, before, before) {return}', "unexpected listing"),
    ("private", t8, "cli/verify_shared.odin", 'if !reuse.private_directory(dir, create, state.allocator)',
     'if !reuse.private_directory(dir, create, state.allocator) && false', "unsafe shared directory was accepted"),
    ("product", t9, "cli/verify_shared.odin", 'return !strings.contains(string(data), state.root)',
     'return true || !strings.contains(string(data), state.root)', "stored a path-bearing product"),
    ("use-lock", t10, "reuse/store.odin",
     "guard, status := record_store_lock(s, allocator)\n\tif status != .Locked {return .Io}\n\tdefer file_unlock(&guard)\n\tcomplete := false",
     "complete := false", "shared lookup bypassed the store lock"),
    ("prune-lock", t10, "reuse/store.odin",
     "guard, status := record_store_lock(s, allocator)\n\tif status != .Locked {return .Io}\n\tdefer file_unlock(&guard)\n\treturn prune_records_locked",
     "return prune_records_locked", "prune bypassed the store lock"),
    ("touch", t10, "reuse/store.odin", 'touched := program_touch(lock)', 'touched := lock != 0', "did not refresh"),
    ("age", t10, "reuse/store.odin", 'protected || at >= now - STORE_LIVE_SECONDS',
     'protected || false && at >= now - STORE_LIVE_SECONDS', "prune removed"),
    ("tty", t11, "cli/builds_odin_posix.odin", "if !waited && posix.isatty(2) {",
     "if !waited {", "nonterminal"),
)
MODEL_EDITS = ((PASSES, "if (bound and r == 1) content(r) + 2 else content(r)", "content(r)"),
               (PRUNE, "val locked = true", "val locked = false"))


def source_control(directory, edit, replay):
    name, case, file, old, new, diagnostic = edit
    tree = mutation_tree(directory, name, ("cli", "ir", "support", "formal", "reuse", "quint-odin",
                                           "lean-odin", "tests/parity_native/spec"))
    replace(tree / file, old, new)
    binary = RAVEN
    if name in {"age", "prune-lock"}:
        shutil.copytree(ROOT / "tests/shared_passes/replay", tree / "tests/shared_passes/replay")
        replay = native_build(directory, real_tool("odin"), tree / "tests/shared_passes/replay", name + "-replay")
    else:
        mutant = native_build(directory, real_tool("odin"), tree / "cli", name + "-raven")
        aliases = tree / "bin"
        command([mutant, "install", aliases], tree, None, directory)
        binary = aliases / "raven"
    try:
        args = (replay,) if case is t10 else (name,) if case is t2 else ()
        case(directory / (name + "-case"), binary, *args)
    except (AssertionError, Failed) as err:
        require(diagnostic in str(err), f"{name} failed for an unrelated reason\n{err}")
    else:
        raise AssertionError(f"{name} survived")
    print(f"{name} rejected", flush=True)


def model_control(directory, spec, old, new):
    mutant = directory / spec.name
    shutil.copyfile(spec, mutant)
    replace(mutant, old, new)
    result = command([RAVEN, "quint", "verify", mutant, "--invariant", "safe"], ROOT, None, directory, 1)
    require("violated safe: veil," in result.stdout, shown(result))
    print(f"{spec.stem} model mutant rejected", flush=True)


def main():
    directory = Path(tempfile.mkdtemp(prefix="shared-passes.", dir=ROOT / ".raven")).resolve()
    print(f"Complete command logs under {directory}", flush=True)
    selected = set(sys.argv[1:])
    require(selected <= {case.__name__ for case in CASES}, f"unknown cases: {selected}")
    cases = [case for case in CASES if not selected or case.__name__ in selected]
    replay = native_build(directory, real_tool("odin"), "tests/shared_passes/replay", "replay") \
        if t10 in cases or t12 in cases else None
    with ThreadPoolExecutor(max_workers=3) as pool:
        work = {pool.submit(case, directory / case.__name__, RAVEN,
                            *((replay,) if case in (t10, t12) else ())): case for case in cases}
        failures = []
        for task in as_completed(work):
            name = work[task].__name__
            try:
                task.result()
            except Exception as error:
                failures.append(name)
                print(f"{name} failed: {error}", flush=True)
            else:
                print(f"{name} passed", flush=True)
        require(not failures, f"failed shared pass cases: {failures}")

        def controls():
            checks = [pool.submit(source_control, directory, edit, replay) for edit in EDITS if edit[1] in cases]
            if t12 in cases:
                checks.extend(pool.submit(model_control, directory, *edit) for edit in MODEL_EDITS)
            failures = []
            for check in as_completed(checks):
                try:
                    check.result()
                except Exception as error:
                    failures.append(str(error))
                    print(error, flush=True)
            require(not failures, f"{len(failures)} shared pass controls failed")

        anchors = [Anchor(name, file, old) for name, _, file, old, _, _ in EDITS]
        anchors.extend(Anchor(spec.stem, str(spec.relative_to(ROOT)), old) for spec, old, _ in MODEL_EDITS)
        gate("test:shared-passes", len(cases), anchors, controls, root=ROOT)


if __name__ == "__main__":
    main()
