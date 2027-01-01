"""Pass reuse acceptance checks and source mutation controls."""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from check_modes import controls
from fault_controls import Anchor, gate
import tempfile
import time
import zlib

from init_run import computed_output
from project_verify import FAKE, model, require, real_tool, shown, write

ROOT = Path(__file__).resolve().parents[1]
RAVEN = ROOT / "bin/raven"
SPEC = ROOT / "specs/verify_reuse.qnt"
PROOFS = ROOT / "proofs/ReuseRuleProofs.lean"
REGRESSION = ROOT / "tests/regression/verify-reuse-failure-drops.itf.json"
TIMEOUT = 1800
ALL = {
    "definitions proofs/L.lean", "proof proofs/P.lean", "proof proofs/Q.lean",
    "model specs/base.qnt", "model specs/m.qnt", "model specs/other.qnt",
    "build r", "replay r (specs/m.qnt)", "replay r (1 checked-in trace)",
}
BUILD = {"build r"}
REPLAY_MODEL = {"replay r (specs/m.qnt)"}
REPLAY_TRACE = {"replay r (1 checked-in trace)"}
MODEL_M = {"model specs/m.qnt"}
REPLAYS = REPLAY_MODEL | REPLAY_TRACE
BUILD_REPLAYS = BUILD | REPLAYS
BOTH = BUILD_REPLAYS | MODEL_M
LEAN = {"definitions proofs/L.lean", "proof proofs/P.lean", "proof proofs/Q.lean"}
Q = {"proof proofs/Q.lean"}
P = {"proof proofs/P.lean"}
EXTRACT = {
    "extraction proofs/E.lean", "extraction specs/e.qnt",
    "vectors proofs/E.lean", "vectors specs/e.qnt",
    "model specs/e.qnt",  # needs its extraction to be current, so it follows the Odin source too
}
ALL_EXTRACT = EXTRACT | {"definitions proofs/E.lean"}

FAKE_PREFIX = r'''
from pathlib import Path
name = Path(sys.argv[0]).name
args = sys.argv[1:]
if args[:1] in (["--version"], ["version"], ["root"], ["--show-sdk-path"]):
    with open(os.environ["FAKE_LOG"], "a") as log:
        log.write(json.dumps({"tool": name, "args": args}) + "\n")
    if args[:1] == ["root"]:
        print(os.environ["FAKE_ODIN_ROOT"])
    elif args[:1] == ["--show-sdk-path"]:
        print("/sdk")
    else:
        print(Path(os.environ["FAKE_CONTROL"], name + ".version").read_text())
    sys.exit(0)
if "FAKE_CONTROL" in os.environ and not (name == "quint" and len(args) > 1 and Path(args[1]).name == "warm.qnt"):
    checked = {"LANG", "LC_ALL", "TZ", "SDKROOT", "NODE_OPTIONS", "NODE_EXTRA_CA_CERTS",
               "ODIN_CHECK_CONTROLS", "LEAN_NAT_MAX_SIZE", "QUINT_RETRY_NONDET_SMALLER_THAN", "MY_SECRET"}
    environment = {key: value if key in checked else None for key, value in os.environ.items()}
    with open(Path(os.environ["FAKE_CONTROL"], "environment.log"), "a") as log:
        log.write(json.dumps({"tool": name, "env": environment}) + "\n")
if name == "runner" and "FAKE_CONTROL" in os.environ:
    import hashlib
    control = Path(os.environ["FAKE_CONTROL"])
    if (control / "skip-trace-hash").exists():
        sys.exit(0)
    with open(control / "traces.log", "a") as log:
        log.write(json.dumps([(Path(arg).name, hashlib.sha256(Path(arg).read_bytes()).hexdigest())
                              for arg in args]) + "\n")
    if (control / "runner-fails").exists():
        sys.exit(1)
if name == "lean" and any(Path(a).name == "Q.lean" for a in args) and args[:1] != ["--run"]:
    control = Path(os.environ["FAKE_CONTROL"])
    if (control / "hold").exists():
        (control / ("inside." + str(os.getppid()))).touch()
        deadline = time.monotonic() + 1800
        while not (control / "release").exists():
            if time.monotonic() >= deadline:
                sys.exit(90)
            time.sleep(0.01)
    if os.environ.get("FAKE_Q_EXIT") == "signal":
        os.kill(os.getpid(), signal.SIGTERM)
    if os.environ.get("FAKE_Q_EXIT"):
        sys.exit(int(os.environ["FAKE_Q_EXIT"]))

if "FAKE_CONTROL" in os.environ:
    import atexit
    control = Path(os.environ["FAKE_CONTROL"])
    if name == "quint" and "--out-itf" in args and (control / "large-trace").exists():
        pattern = args[args.index("--out-itf") + 1]
        if Path(args[1]).name == "m.qnt" and args[0] != "test":
            atexit.register(os.truncate, pattern.replace("{seq}", "0"), 129 * 1024 * 1024)
    if name == "odin" and (control / "large-runner").exists():
        def extend_runner(path):
            with open(path, "ab") as runner:
                runner.write(b"\n#" + b" " * (65 * 1024 * 1024) + b"\n")
        for arg in args:
            if arg.startswith("-out:"):
                atexit.register(extend_runner, arg[5:])
'''


class Lab:
    def __init__(self, directory: Path, binary: Path = RAVEN):
        self.directory, self.binary = directory, binary
        self.project = directory / "my project"
        self.project.mkdir(parents=True)
        self.control = directory / "controls"
        self.control.mkdir()
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("RAVEN_")}
        self.env.pop("LEAN_PATH", None)
        self.env.update(GIT_CEILING_DIRECTORIES=str(directory),
                        RAVEN_BUILD_ROOT=str(directory / "builds"),
                        RAVEN_VERIFY_SLOT_DIR=str(directory / "verify-slots"),
                        RAVEN_VERIFY_SLOTS="4",
                        FAKE_LOG=str(directory / "fake.log"), FAKE_CONTROL=str(self.control),
                        FAKE_ODIN_ROOT=str(directory / "odin root"),
                        QUINT_HOME=str(directory / "quint home"))
        self.output = computed_output(self.project, self.env["RAVEN_BUILD_ROOT"])
        self.store = self.output / "verify-store/v1"
        self.log = Path(self.env["FAKE_LOG"])
        code = "import json, os, re, shutil, signal, sys, time\n" + FAKE_PREFIX + FAKE
        for name in ("odin", "quint", "lean", "cc", "xcrun"):
            path = directory / "tools" / name
            write(path, f"#!{sys.executable} -I\n{code}")
            path.chmod(0o755)
            self.env[f"RAVEN_TOOL_{name.upper()}"] = str(path)
            write(self.control / f"{name}.version", f"{name} 1\n")
        write(Path(self.env["FAKE_ODIN_ROOT"]) / "core/base.odin", "fake core")
        write(Path(self.env["FAKE_ODIN_ROOT"]) / "base/base.odin", "fake base")
        write(Path(self.env["QUINT_HOME"]) / "rust-evaluator-test/evaluator", "evaluator")

    def config(self, update=None):
        path = self.project / "raven.json"
        data = json.loads(path.read_text()) if path.exists() else {"version": 1}
        if update:
            update(data)
            write(path, json.dumps(data))
        return data

    def setup(self):
        files = {
            "proofs/L.lean": "def n : Nat := 0\n",
            "proofs/P.lean": "import proofs.L\ntheorem p : True := trivial\n",
            "proofs/Q.lean": "theorem q : True := trivial\n",
            "specs/base.qnt": model("base"),
            "specs/m.qnt": model("m", '  import base.* from "./base"\n'),
            "specs/other.qnt": model("other"),
            "r/main.odin": 'package main\nimport q "../quint-odin"\nimport v "../vendor/v"\ntable :: #load("table.txt")\nmain :: proc() {}\n',
            "r/table.txt": "data",
            "r/saved.itf.json": '{"vars":["x"],"states":[{"x":{"#bigint":"1"}}]}',
            "quint-odin/q.odin": "package quint_odin\n",
            "vendor/v/v.odin": 'package v\nforeign import lib "libv.a"\n',
            "vendor/v/libv.a": "fake archive",
            "raven.json": json.dumps({"version": 1, "replays": {"r": {"models": ["specs/m.qnt"], "inputs": []}}}),
        }
        for path, content in files.items():
            write(self.project / path, content)

    def run(self, *args, env=None, code=0):
        return command([self.binary, "verify", "--jobs", "2", *args], self.project,
                       dict(self.env, **(env or {})), self.directory, code)


def command(argv, cwd, env, directory, expected=0):
    result = subprocess.run([str(x) for x in argv], cwd=cwd, env=env, capture_output=True,
                            text=True, errors="replace", timeout=TIMEOUT)
    with tempfile.NamedTemporaryFile(dir=directory, prefix="cmd-", suffix=".log", mode="w", delete=False) as log:
        log.write(f"{list(map(str, argv))!r}\n{shown(result)}")
    if expected is not None:
        require(result.returncode == expected, f"{log.name}\n{shown(result)}")
    return result


def labels(stdout, expression):
    return set(re.findall(expression, stdout, re.M))


def expect(result, ran, reused, failed=frozenset()):
    actual = labels(result.stdout, r"^ok +(.+?) \([0-9.]+ s\)$")
    reused_actual = labels(result.stdout, r"^reused  (.+)$")
    failures = labels(result.stdout, r"^FAIL +(.+?) \([0-9.]+ s\)$")
    require((actual, reused_actual, failures) == (ran, reused, failed),
            f"expected {(ran, reused, failed)}, got {(actual, reused_actual, failures)}\n{shown(result)}")
    require(f"{len(ran)+len(failed)} ran, {len(reused)} reused" in result.stdout, shown(result))


def start(lab):
    lab.setup()
    expect(lab.run(), ALL, set())
    return lab


def u1(lab):
    start(lab)
    lab.log.unlink()
    expect(lab.run(), set(), ALL)
    allowed = {("--version",), ("version",), ("root",), ("--show-sdk-path",)}
    require(all(tuple(json.loads(line)["args"]) in allowed for line in lab.log.read_text().splitlines()),
            lab.log.read_text())
    require(not list(lab.output.glob("verify.*")), "unexpected run directory")


def u2(lab):
    start(lab)
    def check(want, env=None):
        expect(lab.run(env=env), want, ALL-want)
        expect(lab.run(env=env), set(), ALL)

    for path in lab.project.rglob("*"):
        if path.is_file():
            os.utime(path)
    write(lab.project / "raven.json", json.dumps(lab.config(), indent=4))
    check(set())
    cases = [
        ("specs/base.qnt", {"model specs/base.qnt"} | MODEL_M | REPLAY_MODEL | BUILD),
        ("specs/m.qnt", MODEL_M | REPLAY_MODEL),
        ("specs/other.qnt", {"model specs/other.qnt"}),
        ("proofs/L.lean", LEAN-Q),
        ("r/saved.itf.json", REPLAY_TRACE),
        ("r/table.txt", BOTH), ("vendor/v/v.odin", BUILD_REPLAYS), ("vendor/v/libv.a", BUILD_REPLAYS),
        ("vendor/v/w.odin", BUILD_REPLAYS), ("@odin", BUILD_REPLAYS), ("@quint", {"model specs/base.qnt", "model specs/other.qnt"} | MODEL_M | REPLAY_MODEL | BUILD),
        ("@core", BOTH), ("@evaluator", {"model specs/base.qnt", "model specs/other.qnt"} | MODEL_M | REPLAY_MODEL | BUILD),
        ("@lean-version", LEAN), ("@odin-version", BOTH),
    ]
    for name, want in cases:
        special = {
            "@odin": Path(lab.env["RAVEN_TOOL_ODIN"]), "@quint": Path(lab.env["RAVEN_TOOL_QUINT"]),
            "@core": Path(lab.env["FAKE_ODIN_ROOT"]) / "core/base.odin",
            "@evaluator": Path(lab.env["QUINT_HOME"]) / "rust-evaluator-test/evaluator",
            "@lean-version": lab.control / "lean.version", "@odin-version": lab.control / "odin.version",
        }
        path = special.get(name, lab.project / name)
        if name == "vendor/v/w.odin":
            write(path, "package v\n")
        elif name == "r/saved.itf.json":
            write(path, path.read_text() + " ")
        else:
            with path.open("a") as f:
                f.write("\n// edit\n" if path.suffix in (".qnt", ".odin") and not name.startswith("@") else
                        "\n-- edit\n" if path.suffix == ".lean" else "\n# edit\n")
        check(want)
    q = lab.project / "proofs/Q.lean"
    st = q.stat()
    q.write_text(q.read_text().replace("theorem q", "theorem z"))
    os.utime(q, ns=(st.st_atime_ns, st.st_mtime_ns))
    check(Q)
    for key, number in (("samples", 20), ("steps", 5), ("seed", 79)):
        lab.config(lambda cfg: cfg.setdefault("models", {}).setdefault("specs/other.qnt", {}).update({key: number}))
        check({"model specs/other.qnt"})
    lab.config(lambda cfg: cfg["replays"]["r"].update(flags=["-define:SMALL=true"]))
    check(BUILD_REPLAYS)
    check(BUILD_REPLAYS, {"RAVEN_ODIN_FLAGS": "-define:BASE=1"})


def records(lab):
    return sorted(p for p in lab.store.iterdir() if re.fullmatch(r"[a-f0-9]{64}", p.name))


def record_for(lab, label):
    return next(p for p in records(lab) if p.is_file() and f"\npart {label}\n" in p.read_text())


def u3(lab):
    start(lab)
    write(lab.project / "proofs/Q.lean", "theorem qq : True := trivial\n")
    for code in ("1", "3", "signal"):
        for _ in range(2):
            result = lab.run(env={"FAKE_Q_EXIT": code}, code=1)
            expect(result, set(), ALL-Q, Q)
            require("cannot store passes" not in result.stdout, shown(result))
    require(sum("part proof proofs/Q.lean\n" in p.read_text() for p in records(lab)) == 1,
            "stored a non-pass")


def u4(lab):
    start(lab)
    expect(lab.run("--fresh", env={"FAKE_Q_EXIT": "1"}, code=1), ALL-Q, set(), Q)
    expect(lab.run(), Q, ALL-Q)


def u5(lab):
    start(lab)
    runner = lab.project / "r/main.odin"
    source = runner.read_text()
    write(runner, source.replace('#load("table.txt")', "#load(NAME)"))
    for ran in (BOTH, BUILD_REPLAYS):
        result = lab.run()
        expect(result, ran, ALL-ran)
        require("cannot resolve Odin load" in result.stdout, shown(result))
    write(runner, source)
    for _ in range(2):
        result = lab.run(env={"RAVEN_ODIN_FLAGS": "-extra-linker-flags:-lx"})
        expect(result, BUILD_REPLAYS, ALL-BUILD_REPLAYS)
        require("cannot identify inputs of Odin flag" in result.stdout, shown(result))
    write(runner, source + '\n@(extra_linker_flags="-lc") foreign import c "system:c"\n')
    for _ in range(2):
        result = lab.run()
        expect(result, BUILD_REPLAYS, ALL-BUILD_REPLAYS)
        require("cannot resolve Odin extra_linker_flags" in result.stdout, shown(result))
    write(runner, source)
    proof = lab.project / "proofs/Q.lean"
    write(proof, proof.read_text() + '\n-- IO\ndef harmless := "IO"\n')
    expect(lab.run(), Q, ALL-Q)
    expect(lab.run(), set(), ALL)
    write(proof, proof.read_text() + "\ndef x : IO Unit := pure ()\n")
    expect(lab.run(), Q, ALL-Q)
    expect(lab.run(), set(), ALL)
    write(proof, proof.read_text() + "#eval x\n")
    for _ in range(2):
        result = lab.run()
        expect(result, Q, ALL-Q)
        require("Lean uses IO" in result.stdout, shown(result))
    for _ in range(2):
        result = lab.run(env={"LEAN_PATH": ". lean"})
        expect(result, LEAN, ALL-LEAN)
        require("LEAN_PATH is set" in result.stdout, shown(result))
    lab.config(lambda cfg: cfg["replays"]["r"].pop("inputs"))
    write(runner, source.replace("package main", 'package main\nimport "core:sys/posix"'))
    for ran in (BUILD_REPLAYS | Q, REPLAYS | Q):
        result = lab.run()
        expect(result, ran, ALL-ran)
        require("list what the replay reads" in result.stdout, shown(result))
    lab.config(lambda cfg: cfg.setdefault("models", {}).update({
        "specs/other.qnt": {"verify": ["safe"], "engine": {"name": "tlc", "reason": "test"}}}))
    result = lab.run("--list", code=0)
    require("Java checkers are not identified" in result.stdout, shown(result))


def u6(lab):
    start(lab)
    fixture = lab.project / "r/fixtures/f"
    write(fixture, "a")
    lab.config(lambda cfg: cfg["replays"]["r"].update(inputs=["r/fixtures"]))
    expect(lab.run(), BOTH, ALL-BOTH)
    write(fixture, "b")
    expect(lab.run(), REPLAYS, ALL-REPLAYS)
    expect(lab.run(), set(), ALL)


def u7(lab):
    start(lab)
    path = record_for(lab, next(iter(Q)))
    good = path.read_bytes()
    other = record_for(lab, next(iter(P)))
    for data in (b"", good[:40], good[:-2] + bytes([49 if good[-2] == 48 else 48]) + b"\n", b"x"*5000, other.read_bytes()):
        path.write_bytes(data)
        expect(lab.run(), Q, ALL-Q)
    path.unlink()
    path.mkdir()
    expect(lab.run(), Q, ALL-Q)
    require(path.is_dir(), "replaced directory")
    path.rmdir()
    path.symlink_to(other)
    expect(lab.run(), Q, ALL-Q)
    require(path.is_symlink(), "replaced symlink")


def u8(lab):
    start(lab)
    expect(lab.run("--fresh"), ALL, set())
    for value in ("1", "yes", "0", ""):
        ran = ALL if value in ("1", "yes") else set()
        expect(lab.run(env={"RAVEN_VERIFY_FRESH": value}), ran, ALL-ran)
    expect(lab.run(), set(), ALL)


@contextmanager
def held(lab, count):
    write(lab.control / "hold", "")
    with (lab.directory / "held.log").open("w+") as stream:
        processes = []
        try:
            for _ in range(count):
                processes.append(subprocess.Popen([str(lab.binary), "verify", "--jobs", "2"], cwd=lab.project,
                                                  env=lab.env, stdout=stream, stderr=stream))
            deadline = time.monotonic() + TIMEOUT
            while len(list(lab.control.glob("inside.*"))) < count:
                require(all(p.poll() is None for p in processes), "run ended before the hold")
                require(time.monotonic() < deadline, "hold did not start")
                time.sleep(0.01)
            yield
            write(lab.control / "release", "")
            statuses = [p.wait(timeout=TIMEOUT) for p in processes]
            stream.write(f"\nExit statuses: {statuses}\n")
            stream.flush()
            require(statuses == [0] * count, f"{stream.name}: {statuses}")
        finally:
            for p in processes:
                if p.poll() is None:
                    write(lab.control / "release", "")
                    try:
                        p.wait(timeout=TIMEOUT)
                    except subprocess.TimeoutExpired:
                        p.kill()
                        p.wait(timeout=TIMEOUT)


def u9(lab, undo=None):
    for change_back in (False, True) if undo is None else (undo,):
        if (lab.project / "raven.json").exists():
            for p in lab.control.glob("inside.*"):
                p.unlink()
            (lab.control / "release").unlink()
            (lab.control / "hold").unlink()
        else:
            start(lab)
        path = lab.project / "proofs/Q.lean"
        before = f"theorem renamed{int(change_back)} : True := trivial\n"
        write(path, before)
        with held(lab, 1):
            write(path, before + "-- changed\n")
            if change_back:
                write(path, before)
        expect(lab.run(), Q, ALL-Q)


def u10(lab):
    lab.setup()
    with held(lab, 2):
        pass
    expect(lab.run(), set(), ALL)
    require(len(records(lab)) == 9 and not list(lab.store.glob(".new.*")), "invalid store after racing runs")


def u11(lab):
    lab.setup()
    for ran, args in ((ALL, ()), (set(), ()), (ALL, ("--fresh",))):
        snapshot = {p: p.read_bytes() for p in lab.output.rglob("*") if p.is_file()}
        result = lab.run("--list", *args)
        require(labels(result.stdout, r"^would run +(.+): (?:no stored pass for these inputs|--fresh)$") == ran, shown(result))
        require(labels(result.stdout, r"^would reuse +(.+)$") == ALL-ran, shown(result))
        require(snapshot == {p: p.read_bytes() for p in lab.output.rglob("*") if p.is_file()}, "list wrote output")
        if not lab.output.exists():
            expect(lab.run(), ALL, set())


def u12(lab):
    lab.setup()
    lab.store.mkdir(parents=True)
    abandoned = lab.store / ".new.1.abandoned"
    write(abandoned, "incomplete")
    os.utime(abandoned, (1, 1))
    for index in range(4200):
        key = f"{index:064x}"
        body = f"raven-verify-record 1\nresult passed\nkey {key}\npart old\nat 1\n".encode()
        (lab.store / key).write_bytes(body + b"sum " + hashlib.sha256(body).hexdigest().encode() + b"\n")
    expect(lab.run(), ALL, set())
    require(len(records(lab)) <= 4096, f"unbounded store: {len(records(lab))}")
    require(not abandoned.exists(), "stale temporary record was not collected")
    expect(lab.run(), set(), ALL)


def u13(lab):
    lab.setup()
    write(lab.output / "verify-store", "read only")
    result = lab.run()
    expect(result, ALL, set())
    require(result.stdout.count("note: cannot store passes in ") == 1, shown(result))


def u14(lab):
    lab.setup()
    expect(lab.run("proofs"), LEAN, set())
    expect(lab.run(), ALL-LEAN, LEAN)


def u15(lab):
    for path, text in {
        "e/e.odin": "package e\n",
        "ir/cmd/main.odin": "package main\n",
        "specs/e.qnt": "// raven-ir extract-quint (raven-ir/1 quint)\n// source: e\n" + model("e"),
        "proofs/E.lean": "-- raven-ir extract-lean (raven-ir/1 lean)\n-- source: e\nnamespace E\ndef a : Nat := 1\nend E\n",
        "raven.json": '{"version":1}',
    }.items():
        write(lab.project / path, text)
    expect(lab.run(), ALL_EXTRACT, set())
    expect(lab.run(), set(), ALL_EXTRACT)
    for flags, ran in (("-define:A=1", EXTRACT), ("-define:A=1", set()), ("-define:A=2", EXTRACT),
                       ("-extra-linker-flags:-lx", EXTRACT), ("-extra-linker-flags:-lx", EXTRACT)):
        result = lab.run(env={"RAVEN_ODIN_FLAGS": flags})
        expect(result, ran, ALL_EXTRACT-ran)
        if flags.startswith("-extra"):
            require(result.stdout.count("cannot be reused: ") == len(EXTRACT), shown(result))


def u16(lab):
    lab.setup()
    runner = lab.project / "r/main.odin"
    source = runner.read_text().replace('#load("table.txt")', '#load("lib:data.txt")')
    write(runner, source + '\ntables :: #load_directory("lib:tables")\nforeign import a "lib:libc.a"\n')
    lab.config(lambda cfg: cfg["replays"]["r"].update(flags=["-collection:lib=vendor/c"]))
    paths = [lab.project / "vendor/c" / name for name in ("data.txt", "tables/one", "libc.a")]
    for path in paths:
        write(path, "before")
    expect(lab.run(), ALL, set())
    expect(lab.run(), set(), ALL)
    for path, ran in zip(paths, (BOTH, BUILD_REPLAYS, BUILD_REPLAYS)):
        write(path, "after")
        expect(lab.run(), ran, ALL-ran)
        expect(lab.run(), set(), ALL)
    lab.config(lambda cfg: cfg["replays"]["r"].pop("flags"))
    for _ in range(2):
        result = lab.run()
        expect(result, BUILD_REPLAYS, ALL-BUILD_REPLAYS)
        require("unknown Odin collection lib" in result.stdout, shown(result))


SHELL = {"NODE_OPTIONS": "--trace-warnings", "ODIN_CHECK_CONTROLS": "1", "LANG": "ja_JP.UTF-8",
         "NODE_EXTRA_CA_CERTS": "/c.pem", "LC_ALL": "ja_JP.UTF-8", "TZ": "Asia/Tokyo"}
QUINT_ENV = "QUINT_RETRY_NONDET_SMALLER_THAN"
LEAN_ENV = "LEAN_NAT_MAX_SIZE"
MODELS = {part for part in ALL if part.startswith("model ")}
CHILD_ENV = dict(SHELL, SDKROOT="/other", LEAN_NAT_MAX_SIZE="1",
                 QUINT_RETRY_NONDET_SMALLER_THAN="1", MY_SECRET="secret-fixture-value")


def u17(lab):
    start(lab)
    for env in [{key: value} for key, value in SHELL.items()] + [SHELL]:
        expect(lab.run(env=env), set(), ALL)
    for env, ran in [({"SDKROOT": "/other"}, BOTH), ({LEAN_ENV: "1"}, LEAN),
                     ({QUINT_ENV: "1"}, MODELS | REPLAY_MODEL | BUILD), ({"LD_X": "1"}, ALL)]:
        expect(lab.run(env=env), ran, ALL-ran)


def u18(lab):
    lab.setup()
    envlog = lab.control / "environment.log"

    def children():
        rows = [json.loads(line) for line in envlog.read_text().splitlines()]
        return [(row["tool"], row["env"]) for row in rows]

    def fresh():
        envlog.unlink(missing_ok=True)
        expect(lab.run("--fresh", env=dict(CHILD_ENV, RAVEN_KEEP_TEST_SCRATCH="1")), ALL, set())
        rows = children()
        require({"lean", "quint", "odin", "runner"} <= {tool for tool, _ in rows}, str(rows))
        return rows

    rows = fresh()
    removed = {"NODE_OPTIONS", "NODE_EXTRA_CA_CERTS", "ODIN_CHECK_CONTROLS"}
    for tool, env in rows:
        require(not removed.intersection(env), f"unexpected child environment for {tool}")
        if tool in ("lean", "quint"):
            require("SDKROOT" not in env, tool)
        if tool == "runner":
            require(not {"MY_SECRET", "RAVEN_BUILD_ROOT"}.intersection(env), "declared replay environment")
        require((env.get("LANG"), env.get("LC_ALL"), env.get("TZ")) == ("C.UTF-8", "C.UTF-8", "UTC"), tool)
    logs = [path.read_text() for path in lab.output.glob("verify.*/*/log.txt")]
    required = [log for log in logs if "the replay does not see" in log]
    require(len(required) == 2 and all("MY_SECRET" in log and CHILD_ENV["MY_SECRET"] not in log for log in required),
            str(required))

    runner = lab.project / "r/main.odin"
    lab.config(lambda cfg: cfg["replays"]["r"].pop("inputs"))
    fields = {"SDKROOT", "NODE_OPTIONS", "ODIN_CHECK_CONTROLS", LEAN_ENV, QUINT_ENV}
    write(runner, 'package main\nimport "core:sys/posix"\nmain :: proc() {}\n')
    for tool, env in fresh():
        if tool == "runner":
            require(all(env.get(k) == CHILD_ENV[k] for k in fields | {"MY_SECRET"}), "unclaimed replay environment")

    write(runner, 'package main\nimport "../quint-odin"\nmain :: proc() {}\n')
    for tool, env in fresh():
        if tool == "runner":
            require(env.get("MY_SECRET") == CHILD_ENV["MY_SECRET"] and not fields.intersection(env),
                    "claimed replay environment")
    expect(lab.run(env=CHILD_ENV), set(), ALL)
    expect(lab.run(env=dict(CHILD_ENV, NODE_OPTIONS="--no-warnings")), set(), ALL)


def u19(lab):
    start(lab)

    def listed(label, env=None):
        result = lab.run("--list", env=env)
        prefix = f"would run    {label}: "
        return next((line[len(prefix):] for line in result.stdout.splitlines() if line.startswith(prefix)), "")

    def changed(label, name, env=None):
        line = listed(label, env)
        require("changed since the last pass: " + name in line, line)

    changed("build r", "environment SDKROOT", {"SDKROOT": "/other"})
    write(lab.project / "proofs/L.lean", "def n : Nat := 1\n")
    changed("definitions proofs/L.lean", "proofs/L.lean")
    changed("proof proofs/P.lean", "proofs/L.lean")
    lab.config(lambda cfg: cfg.update(models={"specs/other.qnt": {"samples": 19}}))
    changed("model specs/other.qnt", "its command")
    for i in range(5):
        write(lab.project / f"r/file{i}.odin", "package main\n")
    changed("build r", "r/file0.odin, r/file1.odin, r/file2.odin and 2 more")
    description = lab.store / ("last." + hashlib.sha256(b"build r").hexdigest())
    record = lab.store / description.read_text().splitlines()[1][4:]
    raw = description.read_bytes()
    record.unlink()
    old_text = "no stored pass for these inputs"
    require(listed("build r") == old_text, "last description refers to a missing pass")
    description.write_bytes(raw[:-1])
    require(listed("build r") == old_text, "truncated description")
    description.unlink()
    require(listed("build r") == old_text, "missing description")

    lab.run(env={"LEAN_X": "hunter2"})
    result = lab.run("--list", env={"LEAN_X": "changed"})
    require("changed since the last pass: environment LEAN_X" in result.stdout, shown(result))
    require("hunter2" not in shown(result) and all(b"hunter2" not in path.read_bytes()
            for path in lab.store.iterdir() if path.is_file()), "environment value stored or printed")


def u20(lab):
    lab.setup()
    lab.config(lambda cfg: cfg["replays"]["r"].pop("inputs"))
    source = lab.project / "r/main.odin"
    write(source, 'package main\nimport "core:sys/posix"\nmain :: proc() {}\n')
    write(lab.project / "specs/m.qnt", model("m", '  import base.* from "./base"\n  run one = init\n'))
    trace_log = lab.control / "traces.log"

    def run(ran, env=None):
        trace_log.unlink(missing_ok=True)
        expect(lab.run(env=env), ran, ALL-ran)
        traces = [json.loads(line) for line in trace_log.read_text().splitlines()]
        require(len(traces) == 2, str(traces))
        return sorted(traces, key=lambda row: row[0][0])

    expected = run(ALL, {"RAVEN_KEEP_TEST_SCRATCH": "1"})
    first_run, = lab.output.glob("verify.*")
    # Identify the model directory by the named run that only m declares.
    model_dir, = {path.parent.parent for path in first_run.glob("*/runs/one.itf.json")}
    traces = sorted(path for area in ("random", "runs") for path in (model_dir / area).glob("*.itf.json"))
    bundle = bytearray(f"raven-bundle 1 {len(traces)}\n".encode())
    for path in traces:
        payload = path.read_bytes()
        bundle.extend(f"{len(payload)} {path.relative_to(model_dir).as_posix()}\n".encode())
        bundle.extend(payload)
    shutil.rmtree(first_run)
    require(any(name == "one.itf.json" for row in expected for name, _ in row), "named run trace missing")
    for _ in range(2):
        require(run(REPLAYS) == expected, "restored traces differ from the first run")

    snapshot = {p: p.read_bytes() for p in lab.output.rglob("*") if p.is_file()}
    listed = lab.run("--list")
    require(labels(listed.stdout, r"^would reuse +(.+)$") == ALL-REPLAYS, shown(listed))
    require(snapshot == {p: p.read_bytes() for p in lab.output.rglob("*") if p.is_file()}, "list wrote output")

    for label, name in (("model specs/m.qnt", "traces"), ("build r", "runner")):
        record = record_for(lab, label).read_text()
        digest = next(line.split()[1] for line in record.splitlines() if line.startswith("program "))
        product = lab.store / "objects" / digest / name
        good = product.read_bytes()
        if name == "traces":
            require(zlib.decompress(good) == bundle and len(good) < len(bundle),
                    "stored zlib stream differs from independently encoded traces")
            middle = len(good) // 2
            bad = good[:middle] + bytes([good[middle] ^ 1]) + good[middle+1:]
        else:
            bad = good[:-1] + bytes([good[-1] ^ 1])
        require(bad != good and len(bad) == len(good), "same-size corruption was not applied")
        for damaged in (bad, None, good[:len(good)//2]):
            product.chmod(0o700)
            if damaged is None:
                product.unlink()
            else:
                product.write_bytes(damaged)
            try:
                rebuilt = run(REPLAYS | {label})
            except Exception as err:
                raise AssertionError(f"{label} did not rerun with its replays after product damage: {err}") from err
            require(rebuilt == expected, f"rebuilt {name} changed the replay inputs")
            require(run(REPLAYS) == expected, f"restored {name} changed the replay inputs")

    (lab.control / "runner-fails").touch()
    result = lab.run(code=1)
    expect(result, set(), ALL-REPLAYS, REPLAYS)
    directories = list(lab.output.glob("verify.*"))
    require(len(directories) == 1, str(directories))
    remaining = directories[0]
    require(len(list(remaining.glob("*/runner"))) == 1 and list(remaining.glob("*/random/*.itf.json")),
            "a failed replay lost its restored dependencies")
    require(len(list(remaining.iterdir())) == 4, str(list(remaining.iterdir())))


def u21(lab):
    lab.setup()
    write(lab.project / "live/main.odin", 'package main\nimport "core:sys/posix"\nmain :: proc() {}\n')
    write(lab.project / "specs/live.qnt", model("live", "  run liveInput = init\n"))
    lab.config(lambda cfg: cfg["replays"].update(live={"models": ["specs/live.qnt"]}))
    live_products = {"model specs/live.qnt", "build live"}
    live_replay = {"replay live"}
    all_parts = ALL | live_products | live_replay
    expect(lab.run(), all_parts, set())
    for label in live_products | MODEL_M | BUILD:
        present = "\nprogram " in record_for(lab, label).read_text()
        require(present == (label in live_products), f"unexpected product retention for {label}: {present}")
    # Only the live replay's two products and the compiled import of the proof are stored.
    objects = sorted(item.name for entry in (lab.store / "objects").iterdir() for item in entry.iterdir()
                     if item.name in {"olean", "runner", "traces"})
    entries = len(list((lab.store / "objects").iterdir()))
    require(objects == ["olean", "runner", "traces"] and entries == 3, f"unexpected products: {entries}, {objects}")
    require("\nprogram " in record_for(lab, "definitions proofs/L.lean").read_text(), "the import's record names no product")

    trace_log = lab.control / "traces.log"
    first = [json.loads(line) for line in trace_log.read_text().splitlines()]
    live_inputs = next(row for row in first if any(name == "liveInput.itf.json" for name, _ in row))
    for _ in range(2):
        lab.log.unlink()
        trace_log.unlink()
        expect(lab.run(), live_replay, all_parts-live_replay)
        calls = [json.loads(line) for line in lab.log.read_text().splitlines()]
        require(all(call["args"] == ["--version"] for call in calls if call["tool"] == "quint"), str(calls))
        require([json.loads(line) for line in trace_log.read_text().splitlines()] == [live_inputs],
                "live replay inputs changed after restore")
    for value, ran in (("first", BOTH), ("second", BUILD_REPLAYS)):
        write(lab.project / "r/table.txt", value)
        expect(lab.run(), ran | live_replay, all_parts-ran-live_replay)


def u22(lab):
    for control, label, limit in (("large-trace", "model specs/m.qnt", 128),
                                  ("large-runner", "build r", 64)):
        case = Lab(lab.directory / control, lab.binary)
        case.setup()
        case.config(lambda cfg: cfg["replays"]["r"].pop("inputs"))
        write(case.project / "r/main.odin", 'package main\nimport "core:sys/posix"\nmain :: proc() {}\n')
        (case.control / control).touch()
        # Skip payload hashing in the fake runner for this sparse-file limit fixture.
        write(case.control / "skip-trace-hash", "")
        for ran in (ALL, REPLAYS | {label}):
            result = case.run()
            expect(result, ran, ALL-ran)
            require(f"of {label} " in result.stdout and f"{limit} MiB" in result.stdout, shown(result))
            require("\nprogram " not in record_for(case, label).read_text(), f"{label} stored an oversized product")


CASES = (u1, u2, u3, u4, u5, u6, u7, u8, u9, u10, u11, u12, u13, u14, u15, u16, u17, u18, u19, u20, u21, u22)


def real_environment(directory):
    env = {k: v for k, v in os.environ.items() if not k.startswith("RAVEN_")}
    env.pop("LEAN_PATH", None)
    env["RAVEN_BUILD_ROOT"] = str(directory / "builds")
    return env


def r1(directory):
    project = directory / "real project"
    project.mkdir()
    env = real_environment(directory)
    for path, text in {
        "proofs/L.lean": "def n : Nat := 1\n",
        "proofs/P.lean": "import proofs.L\ntheorem p : n = 1 := rfl\n",
        "specs/m.qnt": model("m"),
        "r/main.odin": 'package main\nimport _ "../quint-odin"\nimport "core:os"\nmain :: proc() {if len(os.args) < 2 {os.exit(1)}}\n',
        "raven.json": json.dumps({"version": 1, "replays": {"r": {"models": ["specs/m.qnt"], "inputs": []}}}),
    }.items():
        write(project / path, text)
    command([RAVEN, "init"], project, env, directory)
    args = [RAVEN, "verify", "--jobs", "2"]
    all_parts = {"setup quint-odin", "definitions proofs/L.lean", "proof proofs/P.lean",
                 "model specs/m.qnt", "build r", "replay r"}
    elapsed = []
    for ran in (all_parts, {"setup quint-odin"}):
        then = time.monotonic()
        result = command(args, project, env, directory)
        elapsed.append(time.monotonic()-then)
        expect(result, ran, all_parts-ran)
    with (project / "proofs/L.lean").open("a") as f:
        f.write("-- edited import\n")
    ran = {"setup quint-odin", "definitions proofs/L.lean", "proof proofs/P.lean"}
    expect(command(args, project, env, directory), ran, all_parts-ran)
    print(f"R1 first run {elapsed[0]:.2f}s, second run {elapsed[1]:.2f}s", flush=True)


def r2(directory, odin, closure):
    package = directory / "compile inputs"
    collection = package / "library"
    package.mkdir()
    write(package / "main.odin", '''package main
import d "./dep"
a :: #load("lib:table")
b :: #load_hash("lib:hashed", "crc32")
c :: #exists("lib:flag")
main :: proc() {
    files := #load_directory("lib:tables")
    _ = d.N; _ = a; _ = b; _ = c; _ = files
}
''')
    collection_inputs = {"table": "abc", "hashed": "def", "flag": "yes", "tables/first": "ghi"}
    for name, content in collection_inputs.items():
        write(collection / name, content)
    write(package / "dep/dep.odin", "package dep\nN :: 1\n")
    write(package / "dep/dep_test.odin", "package dep\nT :: #load(\"extra\")\n")
    write(package / "dep/extra", "xyz")
    for i, target in enumerate((ROOT / "tests/verify_schedule/replay", package)):
        exported = directory / f"deps-{i}.json"
        collections = [f"lib={collection}"] if target == package else []
        flags = [f"-collection:{pair}" for pair in collections]
        command([odin, "check", target, "-vet", *flags], ROOT, None, directory)
        command([odin, "build", target, "-o:none", f"-out:{directory}/witness-{i}",
                 f"-export-dependencies:json", f"-export-dependencies-file:{exported}", *flags],
                ROOT, None, directory)
        data = json.loads(exported.read_text())
        result = command([closure, target, *collections], ROOT, None, directory)
        actual = {Path(s).resolve() for s in result.stdout.splitlines()}
        if collections:
            inputs = {collection.resolve() / name for name in collection_inputs}
            require(inputs <= actual, f"missing collection inputs: {inputs-actual}")
        pending = [data]
        expected = set()
        while pending:
            value = pending.pop()
            if isinstance(value, dict):
                pending += list(value) + list(value.values())
            elif isinstance(value, list):
                pending += value
            elif isinstance(value, str) and "/" in value:
                path = Path(value).resolve()
                if path.is_file() and (path.is_relative_to(ROOT) or path.is_relative_to(package.resolve())):
                    expected.add(path)
        require(expected and expected <= actual, f"missing dependency paths: {expected-actual}")


def native_build(directory, odin, package, name):
    command([odin, "check", package, "-vet"], ROOT, None, directory)
    binary = directory / name
    command([odin, "build", package, "-vet", "-o:none", f"-out:{binary}"], ROOT, None, directory)
    return binary


def run_model(directory, odin):
    result = command([RAVEN, "quint", "verify", SPEC, "--invariant", "safe"], ROOT, None, directory)
    require("holds safe: veil," in result.stdout, shown(result))
    print(result.stdout.strip(), flush=True)
    replay = native_build(directory, odin, "tests/verify_reuse/replay", "replay")
    env = dict(os.environ, RAVEN_RUN_DIR=str(directory), RAVEN_QUINT_KEEP_ALL="1")
    trace_dir = directory / "traces"
    trace_dir.mkdir()
    quint = real_tool("quint")
    command([quint, "run", SPEC, "--backend", "rust", "--invariant", "safe", "--max-samples", "300",
             "--max-steps", "45", "--n-traces", "160", "--seed", "42",
             "--out-itf", trace_dir / "{seq}.itf.json", "--verbosity", "1"], ROOT, env, directory)
    traces = sorted(trace_dir.glob("*.itf.json"))
    require(bool(traces), "no model traces")
    command([replay, REGRESSION, *traces], ROOT, env, directory)
    for prop in ("neverReused", "neverBoth", "neverUnstored"):
        result = command([RAVEN, "quint", "refute", SPEC, prop], ROOT, env, directory)
        require(f"violated {prop}:" in result.stdout, shown(result))
    return [REGRESSION, *traces], env


def unit_and_proof(directory, odin):
    for pkg in ("reuse", "formal"):
        command([odin, "check", pkg, "-vet", "-no-entry-point"], ROOT, None, directory)
        command([odin, "test", pkg, "-vet", "-o:none", f"-out:{directory}/{pkg}-unit",
                 "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"], ROOT, None, directory)
    reuse_rule_proof(directory)


def reuse_rule_proof(directory):
    command([ROOT / "bin/raven-ir", "check-lean", "--module", "ReuseRule", "reuse/rule",
             "proofs/extracted/ReuseRule.lean"], ROOT, None, directory)
    result = command([ROOT / "bin/raven-lean", "prove", PROOFS.relative_to(ROOT)], ROOT, None, directory)
    require("axiom audit ok:" in result.stdout, shown(result))


def replace(path, old, new):
    source = path.read_text()
    require(source.count(old) == 1, f"mutation anchor in {path}")
    path.write_text(source.replace(old, new))


def mutation_tree(directory, name, packages):
    tree = directory / name
    tree.mkdir()
    for package in packages:
        shutil.copytree(ROOT / package, tree / package)
    return tree


def proof_mutant(tree, theorem, logs):
    (tree / "proofs/extracted").mkdir(parents=True)
    shutil.copy(PROOFS, tree / "proofs")
    command([ROOT / "bin/raven-ir", "extract-lean", "--module", "ReuseRule", tree / "reuse/rule",
             "-o", tree / "proofs/extracted/ReuseRule.lean"], ROOT, None, logs)
    result = command([ROOT / "bin/raven-lean", "prove", "proofs/ReuseRuleProofs.lean"], tree, None, logs, 1)
    source = PROOFS.read_text().splitlines()
    diagnosed = set()
    helper = {"reuse_iff": "may_reuse_eq", "store_iff": "may_store_eq"}[theorem]
    diagnostics = re.findall(r"^([^\n]+?\.lean):(\d+):\d+: error: ([^\n]+)", result.stdout + result.stderr, re.M)
    for file, line, error in diagnostics:
        require(Path(file).name == PROOFS.name, shown(result))
        declaration = next((entry for entry in reversed(source[:int(line)])
                            if re.match(r"^(theorem|def|structure|namespace|end)\b", entry)), "")
        name = declaration.split()[1] if declaration.startswith("theorem ") else ""
        if name == theorem and error.startswith(("'change' tactic failed", "Tactic `change` failed")):
            diagnosed.add(name)
        else:
            require(name == helper and error.startswith(("Not a definitional equality", "Type mismatch")), shown(result))
    require(diagnosed == {theorem}, f"expected theorem {theorem}, found {diagnosed}\n{shown(result)}")



NATIVE_MUTANTS = (
    ("M1", "reuse/rule/rule.odin", " && record.outcome == .Passed", "", "reuse_iff"),
    ("M2", "reuse/rule/rule.odin", " && same_digest(before.witness, after.witness)", "", "store_iff"),
    ("M3", "reuse/rule/rule.odin", "outcome == .Passed && before.known", "outcome != .Unknown && before.known", "store_iff"),
    ("M4", "reuse/store.odin", "if !ok || !rule.same_digest(checksum, content_digest(body))",
     "_ = checksum\n\tif !ok", ""),
    ("M6", "reuse/store.odin", "temp, temp_err := write_record_temp(s.dir, encoded[:len(body)+len(suffix)], allocator, fault)",
     "temp, temp_err := final, Store_Error.None\n\tif os.write_entire_file(final, encoded[:len(body)+len(suffix)]) != nil {temp_err = .Io}", ""),
)


def native_mutant(directory, odin, traces, env, mutant):
    name, file, old, new, theorem = mutant
    packages = ("reuse", "formal", "quint-odin", "tests/verify_reuse/replay")
    if name in {"M2", "M3", "M4"}:
        packages += ("cli", "ir", "support", "lean-odin", "tests/parity_native/spec")
    tree = mutation_tree(directory, name, packages)
    replace(tree / file, old, new)
    if theorem:
        proof_mutant(tree, theorem, directory)
    if name != "M1":
        package = tree / "tests/verify_reuse/replay"
        binary = native_build(directory, odin, package, name+"-replay")
        result = command([binary, *traces], ROOT, env, directory, 1)
        require("mismatch" in (result.stderr + result.stdout).lower() or
                "action" in (result.stderr + result.stdout).lower(), shown(result))
    if name in {"M2", "M3", "M4"}:
        cli = tree / "cli"
        mutant = native_build(directory, odin, cli, name+"-raven")
        installed = tree / "bin"
        command([mutant, "install", installed], tree, env, directory)
        lab = Lab(directory / (name+"-project"), installed / "raven")
        if name == "M2":
            start(lab)
            path = lab.project / "proofs/Q.lean"
            before = "theorem newQ : True := trivial\n"
            write(path, before)
            with held(lab, 1):
                write(path, before + "-- changed\n")
                write(path, before)
            expect(lab.run(), set(), ALL)
        elif name == "M4":
            start(lab)
            path = record_for(lab, next(iter(Q)))
            good = path.read_bytes()
            path.write_bytes(good[:-2] + bytes([49 if good[-2] == 48 else 48]) + b"\n")
            expect(lab.run(), set(), ALL)
        else:
            start(lab)
            expect(lab.run("--fresh", env={"FAKE_Q_EXIT": "1"}, code=1), ALL-Q, set(), Q)
            result = lab.run(env={"FAKE_Q_EXIT": "1"}, code=1)
            expect(result, set(), ALL-Q, Q)
            require("cannot store passes" in result.stdout, shown(result))
    print(f"{name} rejected", flush=True)


INPUT_EDITS = {'M5': ('reuse/odin_walk.odin', 'odin_source(c, path, dependency, walk, depth+1)', '// Mutant: do not follow imported packages.'), 'M7': ('specs/verify_reuse.qnt', ' and changed(r) == 0', ''), 'M8': ('cli/verify_reuse.odin', 'reuse.add_value(c, fmt.aprintf("odin-flag.%d", i), word)', '_ = word\n\t\t\t_ = i')}

INPUT_EDITS.update({
    "M9": ("cli/verify_run_posix.odin", "env_merge(p.environment, extra[:], p.removed)",
           "env_merge(p.environment, extra[:], nil)"),
    "M10": ("cli/verify_environment.odin", "return .Key if .Compile in policy.groups else .Remove",
            "return .Remove"),
    "M11": ("reuse/described.odin", "if !old_ok || !inputs_live(s, key, allocator)",
            "_ = key\n\tif !old_ok"),
    "M12": ("reuse/program.odin", "found := program_bytes(p.lock, name, bytes)",
            "found := program_bytes(p.lock, name, bytes)\n\tfound.digest = named.digest"),
    "M13": ("cli/verify_products.odin", "!state.choices[i].before.known ||",
            "true || !state.choices[i].before.known ||"),
    "M14": ("reuse/bundle.odin", "packed, -1, {max_output_size = limit}",
            "packed, -1, {max_output_size = 0}"),
    "M15": ("formal/simulated.odin", ' && qualifier != "action"', ""),
    "M16": ("formal/scan.odin", 'if language == .Lean && strings.has_prefix(text[i:], "«") {',
            'if false && language == .Lean && strings.has_prefix(text[i:], "«") {'),
})


def input_mutant(directory, odin, env, name):
    tree = mutation_tree(directory, name, ("cli", "ir", "support", "formal", "reuse", "quint-odin",
                                           "lean-odin", "tests/parity_native/spec", "tests/verify_reuse/closure"))
    path, old, new = INPUT_EDITS[name]
    replace(tree / path, old, new)
    unit_cases = {"M14": ("reuse", "bundle_pack_limits", "accepted output limit"),
                  "M15": ("formal", "simulated_definitions", 'accepted "never"'),
                  "M16": ("formal", "closure_lean_use", "expected use")}
    if name in unit_cases:
        package, test, diagnostic = unit_cases[name]
        binary = directory / f"{name}-unit"
        memory = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
        command([odin, "check", tree / package, "-vet", "-no-entry-point", memory], ROOT, None, directory)
        command([odin, "build", tree / package, "-build-mode:test", "-o:none", memory, f"-out:{binary}"],
                ROOT, None, directory)
        result = command([binary, f"-tests:{test}"], ROOT, None, directory, 1)
        require(f"{package}.{test}" in result.stdout + result.stderr and
                diagnostic in result.stdout + result.stderr, shown(result))
        print(f"{name} rejected", flush=True)
        return
    mutant = native_build(directory, odin, tree / "cli", name+"-raven")
    command([mutant, "install", tree / "bin"], tree, env, directory)
    lab = Lab(directory / (name+"-project"), tree / "bin/raven")
    if name == "M5":
        start(lab)
        with (lab.project / "vendor/v/v.odin").open("a") as f:
            f.write("// changed leaf\n")
        expect(lab.run(), set(), ALL)
        binary = native_build(directory, odin, tree / "tests/verify_reuse/closure", name+"-closure")
        result = command([binary, ROOT / "tests/verify_schedule/replay"], ROOT, env, directory)
        require(not any("/formal/" in p for p in result.stdout.splitlines()), shown(result))
    elif name == "M8":
        try:
            u15(lab)
        except Exception as err:
            require("expected" in str(err) and "got (set()" in str(err), str(err))
        else:
            raise AssertionError("M8 survived")
    else:
        case, diagnostic = {
            "M9": (u18, "unexpected child environment"),
            "M10": (u17, "got (set()"),
            "M11": (u19, "last description refers to a missing pass"),
            "M12": (u20, "build r did not rerun with its replays after product damage"),
            "M13": (u21, "unexpected product retention"),
        }[name]
        try:
            case(lab)
        except Exception as err:
            require(diagnostic in str(err), str(err))
        else:
            raise AssertionError(f"{name} survived")
    print(f"{name} rejected", flush=True)


def model_mutant(directory, env):
    spec = directory / SPEC.name
    shutil.copy(SPEC, spec)
    replace(spec, *INPUT_EDITS["M7"][1:])
    result = command([RAVEN, "quint", "verify", spec, "--invariant", "safe"], ROOT, env, directory, 1)
    require("violated safe: veil," in result.stdout, shown(result))
    print("M7 rejected", flush=True)


def mutations(directory, odin, replay_info, selected=None):
    traces, env = replay_info
    with ThreadPoolExecutor(max_workers=3) as pool:
        pending = [pool.submit(native_mutant, directory, odin, traces, env, mutant)
                   for mutant in NATIVE_MUTANTS if selected is None or mutant[0] in selected]
        pending.extend(pool.submit(input_mutant, directory, odin, env, name)
                       for name in ("M5", "M8", "M9", "M10", "M11", "M12", "M13", "M14", "M15", "M16") if selected is None or name in selected)
        if selected is None or "M7" in selected:
            pending.append(pool.submit(model_mutant, directory, env))
        for result in pending:
            result.result()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--shared-baseline", action="store_true",
                        help="formal and reuse unit tests and the reuse proof passed as mise dependencies")
    parser.add_argument("cases", nargs="*")
    args = parser.parse_args()
    directory = Path(tempfile.mkdtemp(prefix="verify reuse ", dir=ROOT / ".raven"))
    print(f"Complete command logs under {directory}", flush=True)
    if args.cases == ["proof"]:
        reuse_rule_proof(directory)
        return
    odin = real_tool("odin")

    def acceptance(case):
        case(Lab(directory / case.__name__))
        print(f"{case.__name__.upper()} passed", flush=True)

    if args.cases == ["real"]:
        r1(directory)
        closure = native_build(directory, odin, "tests/verify_reuse/closure", "closure")
        r2(directory, odin, closure)
        return
    if args.cases == ["model"]:
        run_model(directory, odin)
        return
    source_names = {entry[0] for entry in NATIVE_MUTANTS} | INPUT_EDITS.keys()
    requested = set(word.upper() for word in args.cases)
    if requested and (requested == {"MUTANTS"} or requested <= source_names):
        require(controls(), "set ODIN_CHECK_CONTROLS=1 to run source controls")
        if not args.shared_baseline:
            unit_and_proof(directory, odin)
        mutations(directory, odin, run_model(directory, odin), None if requested == {"MUTANTS"} else requested)
        return
    if args.cases:
        selected = [case for case in CASES if case.__name__ in args.cases]
        require(len(selected) == len(args.cases), f"unknown case: {args.cases}")
        with ThreadPoolExecutor(max_workers=3) as pool:
            list(pool.map(acceptance, selected))
        return

    with ThreadPoolExecutor(max_workers=3) as pool:
        baseline = [] if args.shared_baseline else [pool.submit(unit_and_proof, directory, odin)]
        replay = pool.submit(run_model, directory, odin)
        checks = [pool.submit(acceptance, case) for case in CASES]
        real = pool.submit(r1, directory)
        def compiler_witness():
            closure = native_build(directory, odin, "tests/verify_reuse/closure", "closure")
            r2(directory, odin, closure)
            print("R2 passed", flush=True)
        witness = pool.submit(compiler_witness)
        for pending in (*baseline, *checks, real, witness):
            pending.result()
        replay_info = replay.result()
    anchors = [Anchor(name, path, old) for name, path, old, *_ in NATIVE_MUTANTS]
    anchors += [Anchor(name, path, old) for name, (path, old, _) in INPUT_EDITS.items()]
    gate("test:verify-reuse", len(CASES) + 3, anchors,
         lambda: mutations(directory, odin, replay_info), root=ROOT)


if __name__ == "__main__":
    main()
