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
from fault_controls import Anchor, gate
import tempfile
import time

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
BOTH = BUILD | REPLAY_MODEL | REPLAY_TRACE | MODEL_M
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
if name == "lean" and any(Path(a).name == "Q.lean" for a in args) and "-o" not in args:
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
        self.env.update(RAVEN_BUILD_ROOT=str(directory / "builds"),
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
        ("specs/m.qnt", MODEL_M | REPLAY_MODEL | BUILD),
        ("specs/other.qnt", {"model specs/other.qnt"}),
        ("proofs/L.lean", LEAN-Q),
        ("r/saved.itf.json", REPLAY_TRACE | BUILD),
        ("r/table.txt", BOTH), ("vendor/v/v.odin", BOTH), ("vendor/v/libv.a", BOTH),
        ("vendor/v/w.odin", BOTH), ("@odin", BOTH), ("@quint", {"model specs/base.qnt", "model specs/other.qnt"} | MODEL_M | REPLAY_MODEL | BUILD),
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
    check(BOTH)
    check(BOTH, {"RAVEN_ODIN_FLAGS": "-define:BASE=1"})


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
    for _ in range(2):
        result = lab.run()
        expect(result, BOTH, ALL-BOTH)
        require("cannot resolve Odin load" in result.stdout, shown(result))
    write(runner, source)
    for _ in range(2):
        result = lab.run(env={"RAVEN_ODIN_FLAGS": "-extra-linker-flags:-lx"})
        expect(result, BOTH, ALL-BOTH)
        require("cannot identify inputs of Odin flag" in result.stdout, shown(result))
    write(runner, source + '\n@(extra_linker_flags="-lc") foreign import c "system:c"\n')
    for _ in range(2):
        result = lab.run()
        expect(result, BOTH, ALL-BOTH)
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
        # The environment is part of every key, so the first such run also
        # repopulates the non-Lean records.
        require("LEAN_PATH is set" in result.stdout, shown(result))
    lab.config(lambda cfg: cfg["replays"]["r"].pop("inputs"))
    write(runner, source.replace("package main", 'package main\nimport "core:sys/posix"'))
    for _ in range(2):
        result = lab.run()
        expect(result, BOTH | Q, ALL-(BOTH | Q))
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
    expect(lab.run(), BOTH, ALL-BOTH)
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
    for path in paths:
        write(path, "after")
        expect(lab.run(), BOTH, ALL-BOTH)
        expect(lab.run(), set(), ALL)
    lab.config(lambda cfg: cfg["replays"]["r"].pop("flags"))
    for _ in range(2):
        result = lab.run()
        expect(result, BOTH, ALL-BOTH)
        require("unknown Odin collection lib" in result.stdout, shown(result))


CASES = (u1, u2, u3, u4, u5, u6, u7, u8, u9, u10, u11, u12, u13, u14, u15, u16)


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
    ("M6", "reuse/store.odin", "temp, temp_err := write_record_temp(s.dir, encoded[:len(body)+len(suffix)], allocator)",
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


def input_mutant(directory, odin, env, name):
    tree = mutation_tree(directory, name, ("cli", "ir", "support", "formal", "reuse", "quint-odin",
                                           "lean-odin", "tests/parity_native/spec", "tests/verify_reuse/closure"))
    path, old, new = INPUT_EDITS[name]
    replace(tree / path, old, new)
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
    else:
        try:
            u15(lab)
        except Exception as err:
            require("expected" in str(err) and "got (set()" in str(err), str(err))
        else:
            raise AssertionError("M8 survived")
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
                       for name in ("M5", "M8") if selected is None or name in selected)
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
