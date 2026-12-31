"""Acceptance tests of `raven verify` in a project (docs/migration/raven-verify.md, section 9).

  python -B tests/project_verify.py            cases P1-P13 and P15-P22, then the mutation controls
  python -B tests/project_verify.py replay     scheduler model replay, then its coverage (P14)
  python -B tests/project_verify.py coverage   the consumer of `replay`; reads RAVEN_TRACE_DIR
  python -B tests/project_verify.py cases P2 M4  only the named ones

Run from the repository root with bin/raven built. Expected values are literals from the rules of
the design, never output of `raven verify`. Independent cases run in at most two workers, each
in its own scratch project below .raven with a space in its path.
"""

from __future__ import annotations

import concurrent.futures as futures
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from check_modes import controls
from fault_controls import Anchor, gate
import tempfile
import traceback

from init_run import Failed, computed_output, real_tool, require, shown, write
from _port_base_common import veil_home

ROOT = Path(__file__).resolve().parents[1]
RAVEN = Path(os.environ.get("RAVEN_TEST_BINARY", ROOT / "bin/raven")).resolve()
TIMEOUT = 1800
WORKERS = 2
MODEL = "specs/verify_schedule.qnt"
ATTRIBUTE = "-custom-attribute:raven_checked,raven_wrap"


# A stand-in for odin, quint and lean: it records its arguments and behaves as $FAKE_CFG says.
FAKE = r'''
import json, os, re, shutil, signal, sys, time
name = os.path.basename(sys.argv[0])
args = sys.argv[1:]
cfg = json.loads(os.environ.get("FAKE_CFG") or "{}")
log = os.environ["FAKE_LOG"]
env = {k: v for k, v in os.environ.items() if k.startswith("RAVEN_LEAN_") or k == "LEAN_PATH"}
fd = os.open(log, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o644)
entry = {"tool": name, "args": args, "env": env}
if name == "runner":
    entry["program"] = sys.argv[0]
os.write(fd, (json.dumps(entry) + "\n").encode())
os.close(fd)
line = " ".join([name, *args])
for key, value in cfg.get("fail", {}).items():
    if key in line:
        sys.stderr.write("FAKE FAILURE of " + key + "\n")
        sys.exit(value)
for key in cfg.get("signal", []):
    if key in line:
        os.kill(os.getpid(), signal.SIGTERM)
        time.sleep(60)

def overlap(gate):
    """Holds each proof until as many are inside as the pool can hold, without timing it."""
    base = os.environ["FAKE_OVERLAP"]
    inside, done, free = (os.path.join(base, n) for n in ("inside", "done", "free"))
    me = str(os.getppid())
    if not gate:
        open(os.path.join(done, me), "w").close()
        os.remove(os.path.join(inside, me))
        return
    open(os.path.join(inside, me), "w").close()
    jobs, total = cfg["overlap"]["jobs"], cfg["overlap"]["total"]
    deadline = time.time() + cfg["overlap"].get("wait", 600)
    while not os.path.exists(os.path.join(free, me)):
        waiting = [n for n in os.listdir(inside) if not os.path.exists(os.path.join(done, n))]
        with open(os.path.join(base, "seen." + me), "a") as f:
            f.write("%d\n" % len(waiting))
        if len(waiting) >= min(jobs, total - len(os.listdir(done))):
            for n in waiting:
                open(os.path.join(free, n), "w").close()
        elif time.time() > deadline:
            sys.stderr.write("overlap: the pool never filled\n")
            sys.exit(1)
        time.sleep(0.02)

if name == "odin":
    if args[:1] == ["version"]:
        print("fake-odin 1")
        sys.exit(0)
    for a in args:
        if a.startswith("-out:"):
            out = a[5:]
            with open(__file__) as source:
                shebang = source.readline()
                body = source.read()
            fixture = {key: os.environ[key] for key in ("FAKE_LOG", "FAKE_CFG", "FAKE_CONTROL") if key in os.environ}
            with open(out, "w") as runner:
                runner.write(shebang + "import os\n")
                for key, value in fixture.items():
                    runner.write(f"os.environ.setdefault({key!r}, {value!r})\n")
                runner.write(body)
            os.chmod(out, 0o755)
    sys.exit(0)
if name == "quint":
    if args == ["--version"]:
        print("fake-quint 1")
        sys.exit(0)
    if "--out-itf" in args:
        pattern = args[args.index("--out-itf") + 1]
        trace = cfg.get("trace", {"vars": ["x"], "states": [{"x": {"#bigint": "1"}}]})
        if args[0] == "test":
            match = args[args.index("--match") + 1]
            names = match[2:-2].split("|")
            trace = cfg.get("run_trace", trace)
        else:
            names = [str(i) for i in range(int(cfg.get("traces", args[args.index("--n-traces") + 1])))]
        for n in names:
            with open(pattern.replace("{seq}", n).replace("{test}", n), "w") as f:
                json.dump(trace, f)
    sys.exit(0)
if name == "lean":
    if args == ["--version"]:
        print("fake-lean 1")
        sys.exit(0)
    if args[:1] == ["--run"]:
        with open(args[-1], "w") as f:
            json.dump({"declarations": 1, "theorems": 1, "problems": [], "exports": []}, f)
        if "overlap" in cfg:
            overlap(False)
        sys.exit(0)
    if "overlap" in cfg and os.path.basename(args[-1]) != "RavenAudited.lean":
        overlap(True)
    if "-o" in args:
        with open(args[args.index("-o") + 1], "w") as f:
            f.write("olean")
    sys.exit(0)
sys.exit(0)
'''

PROOF = "theorem t : True := trivial\n"
RUNNER = 'package main\nimport q "../quint-odin"\nmain :: proc() {}\n'


def model(name: str, extra: str = "") -> str:
    return f"module {name} {{\n  var x: int\n  action init = x' = 0\n  action step = x' = x\n  val safe = true\n{extra}}}\n"


class Lab:
    def __init__(self, scratch: Path, raven: Path = RAVEN):
        self.scratch = scratch
        self.raven = raven
        self.tools = {name: real_tool(name) for name in ("python", "odin", "quint", "lean")}
        base = {k: v for k, v in os.environ.items() if not k.startswith("RAVEN_")}
        directories = list(dict.fromkeys(str(Path(p).parent) for p in self.tools.values()))
        base["PATH"] = os.pathsep.join(directories + [base.get("PATH", "")])
        base["RAVEN_VEIL_HOME"] = veil_home()
        base["QUINT_HOME"] = os.environ.get("QUINT_HOME") or str(Path.home() / ".quint")
        home = scratch / "home"
        home.mkdir(exist_ok=True)
        base.update(HOME=str(home), XDG_CONFIG_HOME=str(home / "config"), RAVEN_BUILD_ROOT=str(scratch / "builds"), RAVEN_TOOL_LEAN=self.tools["lean"], GIT_CONFIG_GLOBAL=os.devnull)
        base["RAVEN_VERIFY_FRESH"] = "1"
        base["RAVEN_VERIFY_SLOT_DIR"] = str(scratch / "verify-slots")
        base["RAVEN_VERIFY_SLOTS"] = "12"
        self.env = base
        fakes = scratch / "fakes"
        fakes.mkdir(exist_ok=True)
        for name in ("odin", "quint", "lean"):
            target = fakes / name
            if not target.exists():
                target.write_text(f"#!{self.tools['python']} -I\n{FAKE}")
                target.chmod(0o755)
        self.fakes = fakes

    def with_raven(self, raven: Path) -> "Lab":
        return Lab(self.scratch, raven)

    def project(self, name: str, git: bool = True) -> Path:
        path = Path(tempfile.mkdtemp(prefix=f"{name} ", dir=self.scratch)) / "my project"
        path.mkdir()
        if git:
            self.command(["git", "init", "-q"], path)
        return path

    def fake_env(self, project: Path, cfg: dict | None = None, extra: dict | None = None) -> dict:
        env = dict(self.env)
        env.update({f"RAVEN_TOOL_{n.upper()}": str(self.fakes / n) for n in ("odin", "quint", "lean")})
        env.update(FAKE_LOG=str(project.parent / "fake.log"), FAKE_CFG=json.dumps(cfg or {}))
        env.update(extra or {})
        return env

    def command(self, argv: list, cwd: Path, env: dict | None = None):
        return subprocess.run([str(a) for a in argv], cwd=cwd, env=env or self.env, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=TIMEOUT)

    def run(self, args: list, cwd: Path, env: dict | None = None):
        return self.command([self.raven, *args], cwd, env)

    def fake_run(self, args: list, project: Path, cfg: dict | None = None, extra: dict | None = None):
        log = project.parent / "fake.log"
        if log.exists():
            log.unlink()
        return self.run(args, project, self.fake_env(project, cfg, extra))


def calls(project: Path, tool: str | None = None) -> list:
    log = project.parent / "fake.log"
    entries = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
    return [e for e in entries if tool is None or e["tool"] == tool]


def files(project: Path, entries: dict) -> None:
    for name, text in entries.items():
        write(project / name, text)


def leftovers(lab: Lab, project: Path) -> list:
    storage = computed_output(project, lab.env["RAVEN_BUILD_ROOT"])
    return sorted(p.name for p in storage.iterdir() if p.name.startswith(("verify.", "renew."))) if storage.is_dir() else []


def logs(project: Path, r) -> dict:
    """The log of each failed part by its label."""
    found = {}
    for label, path in re.findall(r"^failed (.+?): exit \d+, log (.+)$", r.stdout, re.M):
        found[label] = (project / path).read_text()
    return found


# ------------------------------------------------------------------ cases with the real tools

COPIED = [
    "examples/kv_lease", "examples/gate_controller", "examples/tab_focus", "counter", "replay",
    "specs/kv_lease.qnt", "specs/gate_controller_spec.qnt", "specs/tab_focus_spec.qnt", "specs/counter.qnt",
    "specs/extracted/gate_controller.qnt", "specs/extracted/tab_focus.qnt",
    "proofs/Verified.lean", "proofs/GateControllerProofs.lean", "proofs/TabFocusProofs.lean",
    "proofs/extracted/GateController.lean", "proofs/extracted/TabFocus.lean", "lean-odin/lean.odin",
]

REAL_CONFIG = {
    "version": 1,
    "models": {"specs/counter.qnt": {"verify": ["safe"]}},
    "replays": {"replay": {"models": ["specs/counter.qnt"]}},
}

REAL_INVENTORY = """setup        quint-odin
bindings     lean-odin/lean.odin (from proofs/Verified.lean)
extraction   proofs/extracted/GateController.lean (from examples/gate_controller)
extraction   proofs/extracted/TabFocus.lean (from examples/tab_focus)
extraction   specs/extracted/gate_controller.qnt (from examples/gate_controller)
extraction   specs/extracted/tab_focus.qnt (from examples/tab_focus)
codegen      examples/gate_controller/replay/raven.model.json (specs/gate_controller_spec.qnt)
codegen      examples/kv_lease/raven.model.json (specs/kv_lease.qnt)
codegen      examples/tab_focus/replay/raven.model.json (specs/tab_focus_spec.qnt)
proof        proofs/GateControllerProofs.lean
proof        proofs/TabFocusProofs.lean
proof        proofs/Verified.lean
definitions  proofs/extracted/GateController.lean
definitions  proofs/extracted/TabFocus.lean
build        examples/gate_controller/replay
build        examples/kv_lease
build        examples/tab_focus/replay
build        replay
model        specs/counter.qnt (simulate 1000x60)
model        specs/extracted/gate_controller.qnt (typecheck only)
model        specs/extracted/tab_focus.qnt (typecheck only)
model        specs/gate_controller_spec.qnt (simulate 1000x60)
model        specs/kv_lease.qnt (simulate 1000x60)
model        specs/tab_focus_spec.qnt (simulate 1000x60)
check        specs/counter.qnt (safe: veil)
vectors      proofs/extracted/GateController.lean (from examples/gate_controller)
vectors      proofs/extracted/TabFocus.lean (from examples/tab_focus)
vectors      specs/extracted/gate_controller.qnt (from examples/gate_controller)
vectors      specs/extracted/tab_focus.qnt (from examples/tab_focus)
replay       examples/gate_controller/replay (specs/gate_controller_spec.qnt)
replay       examples/kv_lease (specs/kv_lease.qnt)
replay       examples/tab_focus/replay (specs/tab_focus_spec.qnt)
replay       replay (specs/counter.qnt)
raven verify: 33 parts, 0 skipped, 0 unresolved
"""


def real_project(lab: Lab, name: str) -> Path:
    project = lab.project(name)
    for item in COPIED:
        source = ROOT / item
        target = project / item
        target.parent.mkdir(parents=True, exist_ok=True)
        if source.is_dir():
            shutil.copytree(source, target)
        else:
            shutil.copyfile(source, target)
    r = lab.run(["init"], project)
    require(r.returncode == 0, shown(r))
    write(project / "raven.json", json.dumps(REAL_CONFIG, indent=2) + "\n")
    write(project / ".gitignore", ".raven\n_apalache-out\n")
    lab.command(["git", "add", "-A"], project)
    return project


def git_status(lab: Lab, project: Path) -> str:
    return lab.command(["git", "status", "--porcelain"], project).stdout


def p1(lab: Lab) -> None:
    project = real_project(lab, "p1")
    before = git_status(lab, project)
    r = lab.run(["verify", "--list"], project)
    require(r.returncode == 0, shown(r))
    require(r.stdout.startswith(REAL_INVENTORY), "inventory differs:\n" + r.stdout)
    r = lab.run(["verify", "--jobs", "1"], project)
    require(r.returncode == 0, shown(r))
    require("raven verify: 33 passed, 0 failed, 0 blocked, 0 unresolved, 0 skipped\n" in r.stdout, shown(r))
    require(not leftovers(lab, project), f"left over: {leftovers(lab, project)}")
    require(git_status(lab, project) == before, "the run changed the sources:\n" + git_status(lab, project))


def change_line(path: Path, prefix: str) -> None:
    lines = path.read_text().splitlines(keepends=True)
    at = next(i for i, line in enumerate(lines) if line.lstrip().startswith(prefix))
    lines[at] = lines[at].rstrip("\n") + " stale\n"
    path.write_text("".join(lines))


def saved_trace(lab: Lab, project: Path, spec: str, trace: str) -> None:
    (project / trace).parent.mkdir(parents=True, exist_ok=True)
    made = lab.command([lab.tools["quint"], "run", spec, "--backend", "rust", "--invariant", "safe",
                        "--max-samples", "1", "--max-steps", "1", "--seed", "42", "--n-traces", "1",
                        "--out-itf", trace], project)
    require(made.returncode == 0 and (project / trace).is_file(), shown(made))


def p2(lab: Lab) -> None:
    """The case of 2026-12-27: generated files that no longer match their sources."""
    project = real_project(lab, "p2")
    gate_model = "specs/gate_controller_spec.qnt"
    gate_replay = "examples/gate_controller/replay"
    manifest = f"{gate_replay}/raven.model.json"
    trace = "cases/gate.itf.json"
    saved_trace(lab, project, gate_model, trace)
    write(project / "raven.json", json.dumps(REAL_CONFIG | {"traces": {trace: gate_replay}}))
    write(project / "specs/sibling.qnt", model("sibling"))
    changed = {
        "lean-odin/lean.odin": "// Lean: ",
        "specs/extracted/tab_focus.qnt": "// tab_focus.odin:",
        "examples/gate_controller/replay/gate_types.gen.odin": "// raven-codegen-fingerprint",
    }
    originals = {name: (project / name).read_bytes() for name in changed}
    for name, prefix in changed.items():
        change_line(project / name, prefix)
    # The bindings, one extraction and one decoder, and what is built on them.
    selection = ["lean-odin", "specs/extracted/tab_focus.qnt", manifest]
    r = lab.run(["verify", "--jobs", "1", *selection], project)
    require(r.returncode == 1, shown(r))
    failed = sorted(re.findall(r"^failed (.+?): exit", r.stdout, re.M))
    require(failed == [
        "bindings lean-odin/lean.odin",
        "codegen examples/gate_controller/replay/raven.model.json",
        "extraction specs/extracted/tab_focus.qnt",
    ], f"failed: {failed}\n{shown(r)}")
    blocked = re.findall(r"^blocked (.+?): needs (.+)$", r.stdout, re.M)
    require(blocked == [(f"{kind} specs/extracted/tab_focus.qnt", "extraction specs/extracted/tab_focus.qnt")
                        for kind in ("model", "vectors")], f"blocked: {blocked}")
    renewals = re.findall(r"^  renew: (.+)$", r.stdout, re.M)
    require(sorted(renewals) == [
        "raven ir extract-quint --all specs/extracted/tab_focus.qnt",
        "raven lean bindings --all lean-odin/lean.odin",
        "raven quint codegen --all examples/gate_controller/replay/raven.model.json",
    ], f"renewals: {renewals}")
    consumers = [trace, "specs/tab_focus_spec.qnt", "specs/sibling.qnt"]
    stale = lab.run(["verify", "--jobs", "1", *consumers], project)
    require(stale.returncode == 1, shown(stale))
    for line in (
        f"failed codegen {gate_replay}/raven.model.json:",
        f"blocked build {gate_replay}: needs codegen {gate_replay}/raven.model.json",
        f"blocked replay {gate_replay}: needs build {gate_replay}",
        "blocked model specs/tab_focus_spec.qnt: needs extraction specs/extracted/tab_focus.qnt",
        "ok      model specs/sibling.qnt",
    ):
        require(line in stale.stdout, shown(stale))
    require("vectors " not in stale.stdout and "lean-odin/lean.odin" not in stale.stdout, shown(stale))
    for command in renewals:
        words = command.split()
        require(words[0] == "raven", command)
        done = lab.run(words[1:], project)
        require(done.returncode == 0 and "updated " in done.stdout, command + "\n" + shown(done))
    for name, data in originals.items():
        require((project / name).read_bytes() == data, f"{name} differs from the original after renewal")
    r = lab.run(["verify", "--jobs", "1", *selection], project)
    require(r.returncode == 0, shown(r))
    r = lab.run(["verify", "--jobs", "1", *consumers], project)
    require(r.returncode == 0 and f"ok      replay {gate_replay}" in r.stdout and
            "ok      model specs/tab_focus_spec.qnt" in r.stdout, shown(r))
    again = lab.run(["lean", "bindings", "--all"], project)
    require(again.returncode == 0 and again.stdout == "current lean-odin/lean.odin\n", shown(again))

    # Selecting a consumer inherits the finding even when there is no freshness part.
    source = project / "examples/gate_controller/gate_controller.odin"
    original = source.read_bytes()
    source.unlink()
    missing = "unresolved   specs/extracted/gate_controller.qnt: its source is missing: examples/gate_controller"
    for operand in (gate_model, manifest, trace):
        listed = lab.run(["verify", "--list", operand], project)
        require(listed.returncode == 1 and listed.stdout.splitlines().count(missing) == 1, shown(listed))
    r = lab.run(["verify", "--jobs", "1", gate_model, "specs/sibling.qnt"], project)
    require(r.returncode == 1 and missing in r.stdout and "ok      model specs/sibling.qnt" in r.stdout, shown(r))
    source.write_bytes(original)

    sibling_trace = "cases/counter.itf.json"
    saved_trace(lab, project, "specs/counter.qnt", sibling_trace)
    write(project / "raven.json", json.dumps(REAL_CONFIG | {"traces": {trace: gate_replay, sibling_trace: "replay"}}))

    def check_trace_finding(generated: str, reason: str) -> None:
        missing = f"unresolved   {generated}: {reason}"
        listed = lab.run(["verify", "--list", trace], project)
        require(listed.returncode == 1 and missing in listed.stdout, shown(listed))
        r = lab.run(["verify", "--jobs", "1", trace], project)
        require(r.returncode == 1 and missing in r.stdout, shown(r))
        sibling = lab.run(["verify", "--jobs", "1", sibling_trace], project)
        require(sibling.returncode == 0 and "ok      replay replay" in sibling.stdout, shown(sibling))

    binding = f"{gate_replay}/unlinked.odin"
    write(project / binding, "// Generated by raven-lean bindings from unused.exports.json and x\npackage main\n")
    check_trace_finding(binding, "no one Lean file exports the functions it links")
    (project / binding).unlink()
    (project / manifest).unlink()
    check_trace_finding(f"{gate_replay}/gate_types.gen.odin", "generated decoder that no raven.model.json produces")


def p15(lab: Lab) -> None:
    project = lab.project("p15")
    for item in ("examples/bounded_layout", "specs/bounded_layout_spec.qnt", "specs/extracted/bounded_layout.qnt"):
        target = project / item
        target.parent.mkdir(parents=True, exist_ok=True)
        if (ROOT / item).is_dir():
            shutil.copytree(ROOT / item, target)
        else:
            shutil.copyfile(ROOT / item, target)
    r = lab.run(["init"], project)
    require(r.returncode == 0, shown(r))
    r = lab.run(["verify", "--jobs", "1", "examples/bounded_layout"], project,
                dict(lab.env, RAVEN_KEEP_TEST_SCRATCH="1"))
    require(r.returncode == 0, shown(r))
    run_dir = computed_output(project, lab.env["RAVEN_BUILD_ROOT"]) / leftovers(lab, project)[0]
    replays = [p / "log.txt" for p in run_dir.iterdir() if p.name.endswith("-replay")]
    require(len(replays) == 1, f"replays: {replays}")
    text = replays[0].read_text()
    require("not replayed: layoutExhaustiveTest.itf.json has no state variables\n" in text, text)
    command = next(line for line in text.splitlines() if line.startswith("$ "))
    traces = [w for w in command.split() if w.endswith(".itf.json")]
    require(len(traces) == 100 and all("/random/" in t for t in traces), f"{len(traces)} traces: {command[:400]}")

    # With fakes: what reaches the runner.
    fake = lab.project("p15 fakes")
    files(fake, {"r/m.qnt": model("m", "  run one = init\n"), "r/p/main.odin": RUNNER.replace('"../quint-odin"', '"../../quint-odin"')})
    ran = lab.fake_run(["verify", "."], fake)
    require(ran.returncode == 0, shown(ran))
    runner = calls(fake, "runner")
    require(len(runner) == 1 and any(a.endswith("/runs/one.itf.json") for a in runner[0]["args"]), f"the run trace did not reach the runner: {runner}")
    # A model whose only runs are assertions: nothing to replay, the runner is never started.
    only = lab.project("p15 assertions")
    files(only, {"r/m.qnt": "module m { run one = init\n}\n", "r/p/main.odin": RUNNER.replace('"../quint-odin"', '"../../quint-odin"')})
    ran = lab.fake_run(["verify", "."], only, {"run_trace": {"vars": [], "states": [{}]}})
    require(ran.returncode == 1 and not calls(only, "runner"), shown(ran))
    require("no trace with state variables" in "".join(logs(only, ran).values()), shown(ran))
    ran = lab.fake_run(["verify", "."], only, {"run_trace": {"states": [{}]}})
    require(ran.returncode == 1 and not calls(only, "runner"), shown(ran))
    require("unreadable trace of a run" in "".join(logs(only, ran).values()), shown(ran))


# ------------------------------------------------------------------ cases with fakes

def p3(lab: Lab) -> None:
    for name, contents, args, code, message in (
        ("empty", {}, ["."], 1, "raven: nothing to verify under ."),
        ("no formal", {"readme.txt": "x\n", "src/a.odin": "package a\n"}, ["."], 1, "raven: nothing to verify under ."),
        ("selection", {"proofs/P.lean": PROOF, "docs/x.txt": "x\n"}, ["docs"], 1, "raven: nothing to verify under docs"),
        ("missing", {"proofs/P.lean": PROOF}, ["proofz"], 2, "raven: no such path: proofz"),
        ("outside", {"proofs/P.lean": PROOF}, ["../x"], 2, "raven: not a path below the root"),
        ("listed", {}, ["--list"], 1, "raven: nothing to verify under ."),
    ):
        project = lab.project(f"p3 {name}")
        files(project, contents)
        r = lab.fake_run(["verify", *args], project)
        require(r.returncode == code and message in r.stderr, f"{name}: {shown(r)}")
        require(not calls(project), f"{name}: a tool ran: {calls(project)}")


UNRESOLVED = {
    "m/two.qnt": "module a {}\nmodule b {}\n",
    "m/nosafe.qnt": "module nosafe {\n  action init = a\n  action step = b\n}\n",
    "l/Lost.lean": "import Nowhere\ntheorem t : True := trivial\n",
    "g/dec.gen.odin": "// Code generated by raven-quint codegen from x.qnt\npackage main\n",
    "x/ext.lean": "-- raven-ir extract-lean (raven-ir/1 lean)\n-- source: gone\nnamespace Gone\nend Gone\n",
    "w/t.itf.json": '{"vars": ["x"], "states": []}',
    "bind/lean.odin": '// Generated by raven-lean bindings from raven.exports.json and x\npackage lean_odin\n@(link_name = "raven_new") f\n',
    "r/p/main.odin": RUNNER.replace('"../quint-odin"', '"../../quint-odin"'),
}


def p4(lab: Lab) -> None:
    for path, text in UNRESOLVED.items():
        project = lab.project("p4")
        files(project, {"proofs/P.lean": PROOF, path: text})
        r = lab.fake_run(["verify", "."], project)
        named = path.rsplit("/", 1)[0] if path.startswith(("w/", "r/p/")) else path
        require(r.returncode == 1 and f"unresolved   {named}: " in r.stdout, f"{path}: {shown(r)}")
        require(" 0 failed, 0 blocked, " in r.stdout and "0 unresolved, 0 skipped" not in r.stdout.splitlines()[-1], f"{path}: {shown(r)}")


def p5(lab: Lab) -> None:
    contents = {"proofs/P.lean": PROOF, "r/m.qnt": model("m")}
    errors = [
        ('{"version": 1,}', "raven.json: "),
        ('{"version": 1, "version": 1}', "version"),
        ('{}', "version: missing"),
        ('{"version": 2}', "only version 1 is known"),
        ('{"version": 1, "colour": 1}', 'unknown key "colour"'),
        ('{"version": 1, "models": {"r/m.qnt": {"colour": 1}}}', 'unknown key "colour"'),
        ('{"version": 1, "models": {"r/m.qnt": {"steps": 0}}}', "expected a positive integer"),
        ('{"version": 1, "models": {"r/m.qnt": {"steps": "6"}}}', "expected a positive integer"),
        ('{"version": 1, "odin_flags": "x"}', "expected an array of strings"),
        ('{"version": 1, "skip": {"proofs": ""}}', "needs a non-empty reason"),
        ('{"version": 1, "skip": {"/etc": "x"}}', "not a path below the root"),
        ('{"version": 1, "skip": {"r/../proofs": "x"}}', "not a path below the root"),
        ('{"version": 1, "skip": {"nowhere": "x"}}', "no such file or directory: nowhere"),
        ('{"version": 1, "models": {"proofs": {}}}', "no such file: proofs"),
        ('{"version": 1, "models": {"r/m.qnt": {"init": "other"}}}', "no action other"),
        ('{"version": 1, "replays": {"r": {}}}', "replays names no replay program"),
        ('{"version": 1, "bindings": {"r/m.qnt": {"lean": "proofs/P.lean"}}}', "bindings names no generated bindings file"),
        ('{"version": 1, "extractions": {"r/m.qnt": {"flags": []}}}', "extractions names no extraction"),
    ]
    project = lab.project("p5")
    files(project, contents)
    for text, message in errors:
        write(project / "raven.json", text)
        r = lab.fake_run(["verify"], project)
        require(r.returncode == 2 and message in r.stderr and not calls(project), f"{text}: {shown(r)}")
    write(project / "raven.json", '{"version": 9, "colour": 1, "odin_flags": 1, "skip": {"proofs": ""}}')
    r = lab.fake_run(["verify"], project)
    for message in ("only version 1", 'unknown key "colour"', "array of strings", "non-empty reason"):
        require(message in r.stderr, f"all errors at once lack {message}: {shown(r)}")

    project = lab.project("p5 init")
    files(project, {"proofs/P.lean": PROOF, "m/two.qnt": UNRESOLVED["m/two.qnt"]})
    r = lab.fake_run(["init", "--verify"], project)
    require(r.returncode == 0 and r.stdout.startswith("created raven.json\nopen m/two.qnt: "), shown(r))
    written = (project / "raven.json").read_text()
    require(json.loads(written) == {"version": 1, "time": {}, "skip": {"m/two.qnt": ""}}, written)
    for _ in range(2):
        r = lab.fake_run(["init", "--verify"], project)
        require(r.returncode == 0 and r.stdout == "kept raven.json\n" and (project / "raven.json").read_text() == written, shown(r))
    r = lab.fake_run(["verify"], project)
    require(r.returncode == 2 and "needs a non-empty reason" in r.stderr, shown(r))
    write(project / "raven.json", written.replace('""', '"two modules on purpose"'))
    r = lab.fake_run(["verify"], project)
    require(r.returncode == 0 and "skipped      m/two.qnt: two modules on purpose" in r.stdout, shown(r))
    r = lab.fake_run(["init", "--verify", "--check"], project)
    require(r.returncode == 2, shown(r))


def p6(lab: Lab) -> None:
    for requested, jobs, slots in ((1, 1, None), (3, 3, None), (5, 5, None), (None, 6, 6), (2, 2, 6)):
        project = lab.project(f"p6 {requested} slots {slots}")
        files(project, {f"proofs/P{i:02}.lean": PROOF for i in range(12)})
        base = project.parent / "overlap"
        for name in ("inside", "done", "free"):
            (base / name).mkdir(parents=True)
        argv = ["verify", *(["--jobs", str(requested)] if requested else []), "."]
        env = {"FAKE_OVERLAP": str(base)}
        if slots:
            env["RAVEN_VERIFY_SLOTS"] = str(slots)
        settings = {"jobs": jobs, "total": 12, "wait": 120}
        r = lab.fake_run(argv, project, {"overlap": settings}, env)
        if r.returncode != 0:
            details = "\n".join(logs(project, r).values())
            raise Failed(f"--jobs {requested}, slots {slots}\n{shown(r)}\n{details}")
        require("12 passed" in r.stdout, shown(r))
        seen = [int(v) for f in base.glob("seen.*") for v in f.read_text().split()]
        require(max(seen) == jobs, f"--jobs {requested}: at most {max(seen)} overlapped")


def goes_on_project(lab: Lab, name: str) -> Path:
    project = lab.project(name)
    files(project, {
        "proofs/A.lean": PROOF, "proofs/B.lean": PROOF, "proofs/C.lean": PROOF,
        "specs/bad.qnt": model("bad"), "specs/good.qnt": model("good"),
        "r/main.odin": RUNNER + "// specs/good.qnt\n",
    })
    return project


def p7(lab: Lab) -> None:
    project = goes_on_project(lab, "p7")
    cfg = {"fail": {"proofs/B.lean": 7, "quint run specs/bad.qnt": 8, "build r": 9}}
    r = lab.fake_run(["verify", "--jobs", "2", "."], project, cfg)
    require(r.returncode == 1, shown(r))
    require("raven verify: 3 passed, 3 failed, 1 blocked, 0 unresolved, 0 skipped\n" in r.stdout, shown(r))
    require("blocked replay r: needs build r\n" in r.stdout, shown(r))
    require(not calls(project, "runner"), "the replay was started")
    found = logs(project, r)
    require(sorted(found) == ["build r", "model specs/bad.qnt", "proof proofs/B.lean"], f"logs of {sorted(found)}")
    for label, key in (("build r", "build r"), ("model specs/bad.qnt", "quint run specs/bad.qnt"), ("proof proofs/B.lean", "proofs/B.lean")):
        require(f"FAKE FAILURE of {key}" in found[label], f"{label}:\n{found[label]}")
    compiled = {a for c in calls(project, "lean") for a in c["args"] if a.startswith("proofs/")}
    require(compiled == {"proofs/A.lean", "proofs/B.lean", "proofs/C.lean"}, f"proofs run: {compiled}")
    # A failure that nothing waits for decides the exit code by itself.
    r = lab.fake_run(["verify", "."], project, {"fail": {"proofs/A.lean": 7}})
    require(r.returncode == 1 and " 1 failed, 0 blocked," in r.stdout, shown(r))
    # A blocked part alone is a failure too: build fails, replay is blocked.
    r = lab.fake_run(["verify", "."], project, {"fail": {"build r": 9}})
    require(r.returncode == 1 and " 1 failed, 1 blocked," in r.stdout, shown(r))

    project = lab.project("p7 backends")
    backends = ("tlc", "apalache")
    files(project, {f"{name}.qnt": model(name) for name in backends})
    models = {}
    for name in backends:
        engine = {"name": name, "reason": "backend isolation"}
        if name == "apalache":
            engine["max_steps"] = 8
        models[f"{name}.qnt"] = {"verify": ["safe"], "engine": engine}
    write(project / "raven.json", json.dumps({"version": 1, "models": models}))

    def java_checks() -> list[tuple[str, str]]:
        return [(Path(args[1]).name, args[args.index("--backend") + 1])
                for entry in calls(project, "quint") if (args := entry["args"])[0] == "verify"]

    r = lab.fake_run(["verify", "apalache.qnt"], project)
    require(r.returncode == 0 and java_checks() == [("warm.qnt", "apalache"), ("apalache.qnt", "apalache")],
            shown(r) + repr(java_checks()))
    for failed, passed in (backends, backends[::-1]):
        r = lab.fake_run(["verify", "--jobs", "2", "."], project,
                         {"fail": {f"warm.qnt --backend {failed}": 7}})
        require(r.returncode == 1 and f"failed tool {failed}: exit 7" in r.stdout and
                f"blocked check {failed}.qnt: needs tool {failed}" in r.stdout and
                f"ok      check {passed}.qnt" in r.stdout, shown(r))
        expected = [("warm.qnt", failed), ("warm.qnt", passed), (f"{passed}.qnt", passed)]
        require(sorted(java_checks()) == sorted(expected), repr(java_checks()))


def replay_project(lab: Lab, name: str) -> Path:
    project = lab.project(name)
    files(project, {
        "specs/a.qnt": model("a"), "specs/b.qnt": model("b"),
        "r/main.odin": RUNNER, "r/saved.itf.json": '{"vars": ["x"], "states": []}',
        "proofs/P.lean": PROOF,
        "raven.json": json.dumps({"version": 1, "replays": {"r": {"models": ["specs/a.qnt", "specs/b.qnt"], "flags": ["-define:SMALL=true"]}}}),
    })
    return project


def p8(lab: Lab) -> None:
    project = replay_project(lab, "p8")
    r = lab.fake_run(["verify"], project)
    require(r.returncode == 0, shown(r))
    builds = [c["args"] for c in calls(project, "odin") if c["args"][:1] == ["build"]]
    require(len(builds) == 1, f"builds: {builds}")
    require(builds[0][1] == "r" and "-o:none" in builds[0] and ATTRIBUTE in builds[0] and "-define:SMALL=true" in builds[0], str(builds[0]))
    require(not any(a in ("-o:speed", "-o:minimal") for a in builds[0]), str(builds[0]))
    runs = calls(project, "runner")
    require(len(runs) == 3, f"replays: {[len(c['args']) for c in runs]}")
    require(sorted(len(c["args"]) for c in runs) == [1, 100, 100], f"replays: {[len(c['args']) for c in runs]}")


def p9(lab: Lab) -> None:
    project = replay_project(lab, "p9")
    foreign = {f"RAVEN_LEAN_{n}": "/nowhere" for n in ("SRC", "OLEAN", "OUT", "LIB", "PACKAGE", "BINDINGS", "BIN")}
    foreign.update(RAVEN_RUNNER="nowhere", RAVEN_TRACE_DIR="/nowhere", RAVEN_IR_NO_ODIN_CHECK="1")
    r = lab.fake_run(["verify"], project, extra=foreign)
    require(r.returncode == 0, shown(r))
    outputs = []
    for call in calls(project):
        require(not any(v == "/nowhere" for v in call["env"].values()), f"a variable of the caller reached {call}")
        for i, a in enumerate(call["args"]):
            if a.startswith("-out:"):
                outputs.append(a[5:])
            if a == "--out-itf" and call["tool"] == "quint":
                outputs.append(call["args"][i + 1])
    require(len(outputs) == len(set(outputs)) == 3, f"outputs: {outputs}")
    root = computed_output(project, lab.env["RAVEN_BUILD_ROOT"])
    pattern = re.escape(str(root)) + r"/verify\.[^/]+/\d{3}-(build|model)/"
    require(all(re.match(pattern, o) for o in outputs), f"outputs: {outputs}")
    require(len({Path(o).relative_to(root).parts[1] for o in outputs}) == 3, f"two parts share a directory: {outputs}")
    r = lab.fake_run(["verify"], project, {"signal": ["quint run specs/a.qnt"]})
    require(r.returncode == 1 and "failed model specs/a.qnt: exit 143," in r.stdout, shown(r))


def p10(lab: Lab) -> None:
    project = replay_project(lab, "p10")
    files(project, {"proofs/Bad.lean": PROOF})
    cfg = {"fail": {"proofs/Bad.lean": 5}}
    for operand, parts in (("specs/a.qnt", ["build", "model", "replay"]), ("r", ["build", "model", "model", "replay", "replay", "replay"])):
        r = lab.fake_run(["verify", "--list", operand], project, cfg)
        lines = r.stdout.splitlines()
        counts = [i for i, line in enumerate(lines)
                  if line.startswith("raven verify: ") and line.endswith(" unresolved")]
        require(r.returncode == 0 and len(counts) == 1, shown(r))
        count = counts[0]
        require([line.split()[0] for line in lines[:count]] == parts, shown(r))
        labels = (["build r", "model specs/a.qnt", "replay r"] if operand == "specs/a.qnt" else
                  ["build r", "model specs/a.qnt", "model specs/b.qnt",
                   "replay r (specs/a.qnt)", "replay r (specs/b.qnt)", "replay r (1 checked-in trace)"])
        expected = [f"would run    {label}: --fresh" for label in labels]
        expected.append(f"raven verify: {len(parts)} would run, 0 would be reused")
        require(lines[count+1:count+1+len(expected)] == expected and
                all(line.startswith("note:") for line in lines[count+1+len(expected):]), shown(r))
        r = lab.fake_run(["verify", operand], project, cfg)
        require(r.returncode == 0 and not any("Bad.lean" in " ".join(c["args"]) for c in calls(project)), shown(r))


def adversarial_suite():
    spec = importlib.util.spec_from_file_location("cli_adversarial", ROOT / "tests/adversarial/cli/run.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def p11(lab: Lab) -> None:
    suite = adversarial_suite()
    expected = suite.load_expected()["R13"]
    area = Path(tempfile.mkdtemp(prefix="p11 ", dir=lab.scratch))
    old = suite.Lab(area)
    old.bin = lab.raven.parent
    old.install_fakes(old.fakes, suite.TOOLS)
    old.install_fakes(old.mise_lean / "bin", ["lean"])
    for args, config, note in ((["verify"], False, True), (["verify", "--starter"], True, False)):
        tree = old.new_tree("starter")
        if config:
            suite.write(tree / "raven.json", '{"version": 1}')
        result = old.run("native", tree, "raven", args)
        require([result.rc, result.log] == expected, f"{args}: {result.rc} {result.log}\n{result.err}")
        require(("only the starter steps run" in result.err) == note and "only the starter" not in result.out, result.err)


def p12(lab: Lab) -> None:
    plain = lab.project("p12 plain", git=False)
    files(plain, {"proofs/P.lean": PROOF, "nested/.git/x": "", "nested/Q.lean": PROOF, ".hidden/H.lean": PROOF})
    r = lab.fake_run(["verify", "--list", "."], plain)
    require(r.returncode == 0 and "proof        proofs/P.lean" in r.stdout and "nested/Q.lean" not in r.stdout, shown(r))
    require("not searched nested: another checkout" in r.stdout and "skipped      .hidden: formal files in a dot directory" in r.stdout, shown(r))

    ignored = lab.project("p12 ignored")
    files(ignored, {"proofs/P.lean": PROOF, "out/Q.lean": PROOF, ".gitignore": "out/\n"})
    r = lab.fake_run(["verify", "--list", "."], ignored)
    require(r.returncode == 0 and "out/Q.lean" not in r.stdout and "proofs/P.lean" in r.stdout, shown(r))

    nested = lab.project("p12 nested")
    files(nested, {"proofs/P.lean": PROOF, "other/Q.lean": PROOF})
    lab.command(["git", "init", "-q"], nested / "other")
    r = lab.fake_run(["verify", "--list", "."], nested)
    require(r.returncode == 0 and "not searched other: another checkout; run raven verify there" in r.stdout and "other/Q.lean" not in r.stdout, shown(r))

    broken = lab.project("p12 broken", git=False)
    files(broken, {"proofs/P.lean": PROOF, ".git": "gitdir: /nowhere\n"})
    r = lab.fake_run(["verify", "--list", "."], broken)
    require(r.returncode == 1 and "git ls-files" in r.stderr and "proof " not in r.stdout, shown(r))


def p18(lab: Lab) -> None:
    from veil_cli import Lab as VeilLab

    with tempfile.TemporaryDirectory(prefix="raven-veil-project-", dir="/tmp") as directory:
        link = Path(directory) / "fixture"
        link.symlink_to(lab.scratch, target_is_directory=True)
        veil = VeilLab(link / "p18", binary=lab.raven)
        veil.env["RAVEN_VERIFY_FRESH"] = "1"
        write(veil.project / "model.qnt", model("model", "  val other = false\n"))
        write(veil.project / "raven.json", json.dumps({"version": 1, "models": {
            "model.qnt": {"verify": ["safe", "other"]},
        }}))
        veil.configure(veil="violation", violated="raven_inv2")
        result = veil.call("verify", ".")
        require(result.returncode == 1 and "failed check model.qnt:" in result.stdout, shown(result))
        compiled, = (e["argv"] for e in veil.events() if e["argv"][0] == "compile")
        require(compiled[compiled.index("--invariant") + 1] == "safe,other", repr(compiled))
        checked, = (e["argv"] for e in veil.events() if e["argv"][0] == "verify")
        require({"raven_inv1", "raven_inv2"} <= set(checked[checked.index("--invariants") + 1:]), repr(checked))
        require("violated other: veil" in "".join(logs(veil.project, result).values()), shown(result))

        write(veil.project / "model.qnt", model("model", "  val other = true\n  action never = all { false, x' = x }\n"))
        for name, config, witness in (
            ("other", {}, "holds other: veil"),
            ("never", {"simulate": "violation", "action_names": ["never"]}, "expected a named definition"),
        ):
            write(veil.project / "raven.json", json.dumps({"version": 1, "models": {
                "model.qnt": {"verify": ["safe"], "refute": [name]},
            }}))
            veil.configure(**config)
            result = veil.call("verify", ".")
            require(result.returncode == 1 and "failed refute model.qnt:" in result.stdout, shown(result))
            sampled, = (args for e in veil.events() if (args := e["argv"])[0] == "run" and
                        "--invariant" in args and args[args.index("--invariant") + 1] == name)
            require(sampled[sampled.index("--seed") + 1] == "42", repr(sampled))
            require(witness in "".join(logs(veil.project, result).values()), shown(result))

        (veil.home / ".raven-ready").unlink()
        veil.configure()
        result = veil.call("verify", ".")
        require(result.returncode == 1 and "failed tool veil:" in result.stdout and "blocked check" in result.stdout,
                shown(result))
        require(not any(e["argv"][0] in ("compile", "verify") for e in veil.events()), repr(veil.events()))

    # Record the refute subcommand's own argv independently of its option parser.
    tree = mutant_tree(lab, "record refute", "cli/quint.odin", "return cmd_refute(rest)",
                       'child := make([dynamic]string)\n'
                       '\t\tappend(&child, "quint", "refute")\n'
                       '\t\tappend(&child, ..rest)\n'
                       '\t\treturn run(child[:])')
    recorder = binary(lab, tree)
    project = lab.project("p18 seeds")
    write(project / "model.qnt", model("model", "  val never = false\n  run example = init\n"))
    for seed in (None, 777):
        entry = {"refute": ["never"]}
        if seed is not None:
            entry["seed"] = seed
        write(project / "raven.json", json.dumps({"version": 1, "models": {"model.qnt": entry}}))
        result = recorder.fake_run(["verify", "model.qnt"], project)
        require(result.returncode == 0, shown(result))
        commands = {args[0]: args for e in work(project, "quint") if (args := e["args"])[1] == "model.qnt"}
        expected = ["refute", "model.qnt", "never", "--main", "model", "--init", "init", "--step", "step"]
        if seed is not None:
            expected += ["--seed", str(seed)]
        require(commands.get("refute") == expected, repr(commands))
        for kind in ("run", "test"):
            argv = commands[kind]
            require(argv[argv.index("--seed") + 1] == str(12345 if seed is None else seed), repr(argv))


def p13(lab: Lab) -> None:
    project = replay_project(lab, "p13")
    traps = project.parent / "traps"
    seen = project.parent / "python.log"
    for name in ("python", "python3"):
        write(traps / name, f"#!/bin/sh\necho {name} >> '{seen}'\nexit 97\n")
        (traps / name).chmod(0o755)
    r = lab.fake_run(["verify"], project, extra={"PATH": f"{traps}{os.pathsep}{lab.env['PATH']}"})
    require(r.returncode == 0 and not seen.exists(), shown(r))


# ------------------------------------------------------------------ explicitly registered custom replays

RECEIPT_REPLAY = "tests/web_editor/receipt_replay"
RECEIPT_MODEL = "specs/receipt.qnt"
RECEIPT_CASES = ["cases/a.itf.json", "cases/b.itf.json"]
RECEIPT_MARKER = ".receipt-argv"
RECEIPT_ITF = '{"vars":["x"],"states":[{"x":{"#bigint":"0"}}]}'
PROJECT_DEFINE = "-define:PROJECT=true"
RECEIPT_DEFINE = "-define:RECEIPT=true"
SMALL_SIMULATION = {"samples": 2, "traces": 1, "steps": 2}

RECEIPT_RUNNER = r'''
package main

import "core:encoding/json"
import "core:fmt"
import "core:os"

#assert(#config(PROJECT, false))
#assert(#config(RECEIPT, false))
FAIL_AFTER_DECODE :: #config(FAIL_AFTER_DECODE, false)

record_args :: proc() -> bool {
    data, encode_err := json.marshal(os.args)
    if encode_err != nil {return false}
    defer delete(data)
    marker, open_err := os.open(".receipt-argv", {.Write, .Create, .Append}, os.Permissions_Default_File)
    if open_err != nil {return false}
    _, write_err := os.write_string(marker, fmt.tprintf("%s\n", string(data)))
    close_err := os.close(marker)
    return write_err == nil && close_err == nil
}

check_trace :: proc(path: string) -> string {
    data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {return "receipt unreadable trace"}
    defer delete(data)
    decoded, decode_err := json.parse(data, spec = .JSON)
    if decode_err != nil {return "receipt malformed JSON"}
    defer json.destroy_value(decoded)
    trace, is_object := decoded.(json.Object)
    if !is_object {return "receipt invalid trace object"}
    vars, is_array := trace["vars"].(json.Array)
    if !is_array || len(vars) != 1 {return "receipt invalid vars"}
    name, is_name := vars[0].(string)
    if !is_name || name != "x" {return "receipt invalid vars"}
    states, has_states := trace["states"].(json.Array)
    if !has_states || len(states) == 0 {return "receipt missing states"}
    for state in states {
        row, is_row := state.(json.Object)
        if !is_row {return "receipt invalid state"}
        x, is_bigint := row["x"].(json.Object)
        if !is_bigint {return "receipt invalid bigint"}
        value, is_string := x["#bigint"].(string)
        if !is_string {return "receipt invalid bigint"}
        if value != "0" {return "receipt wrong x"}
    }
    return ""
}

main :: proc() {
    if !record_args() {
        fmt.eprintln("receipt cannot write argv marker")
        os.exit(6)
    }
    if len(os.args) < 2 {
        fmt.eprintln("receipt missing trace arguments")
        os.exit(7)
    }
    for path in os.args[1:] {
        if reason := check_trace(path); reason != "" {
            fmt.eprintfln("%s: %s", reason, path)
            os.exit(7)
        }
    }
    when FAIL_AFTER_DECODE {
        fmt.eprintln("receipt deliberate failure after decode")
        os.exit(13)
    }
}
'''


def receipt_config() -> dict:
    return {
        "version": 1,
        "odin_flags": [PROJECT_DEFINE],
        "models": {RECEIPT_MODEL: dict(SMALL_SIMULATION)},
        "replays": {RECEIPT_REPLAY: {"models": [RECEIPT_MODEL], "flags": [RECEIPT_DEFINE]}},
    }


def receipt_project(lab: Lab, name: str, source: str = RECEIPT_RUNNER,
                    main_file: str = "main.odin") -> Path:
    project = lab.project(name)
    files(project, {RECEIPT_MODEL: model("receipt"), f"{RECEIPT_REPLAY}/{main_file}": source})
    return project


def receipt_cases(project: Path) -> None:
    for path in reversed(RECEIPT_CASES):
        write(project / path, RECEIPT_ITF)


def inventory(result) -> list[str]:
    """The lines before the count line. The decisions after it must name the same parts in the same order."""
    lines = result.stdout.splitlines()
    count, = [i for i, line in enumerate(lines) if line.startswith("raven verify: ") and line.endswith(" unresolved")]
    kinds = [line.split()[0] for line in lines[:count] if line.split()[0] not in ("skipped", "unresolved")]
    decisions = lines[count+1:count+1+len(kinds)]
    require([line.split()[:3] for line in decisions] == [["would", "run", kind] for kind in kinds]
            and all(line.endswith(": --fresh") for line in decisions), shown(result))
    rest = lines[count+1+len(kinds):]
    if result.returncode == 0:
        require(rest[:1] == [f"raven verify: {len(kinds)} would run, 0 would be reused"], shown(result))
        rest = rest[1:]
    require(all(line.startswith(("raven verify:", "note:")) for line in rest), shown(result))
    return lines[:count]


def work(project: Path, tool: str | None = None) -> list:
    """Tool calls other than the questions that identify a tool for the reuse of passed results."""
    return [c for c in calls(project, tool) if c["args"] not in (["version"], ["root"], ["--version"], ["--show-sdk-path"])]


def receipt_run(lab: Lab, project: Path, operand: str, generated: bool,
                checked: bool, status: int = 0):
    marker = project / RECEIPT_MARKER
    marker.unlink(missing_ok=True)
    before = set(leftovers(lab, project))
    r = lab.run(["verify", "--jobs", "1", operand], project, dict(lab.env, RAVEN_KEEP_TEST_SCRATCH="1"))
    require(r.returncode == status and marker.is_file(), shown(r))
    created = set(leftovers(lab, project)) - before
    require(len(created) == 1, f"verification directories: {created}\n{shown(r)}")
    run = computed_output(project, lab.env["RAVEN_BUILD_ROOT"]) / next(iter(created))
    binaries = list(run.glob("*-build/runner"))
    model_parts = list(run.glob("*-model"))
    traces = list(run.glob("*-model/random/*.itf.json"))
    require(len(binaries) == 1 and len(model_parts) == len(traces) == int(generated),
            f"{binaries=}, {model_parts=}, {traces=}\n{shown(r)}")
    runner = str(binaries[0])
    expected = []
    if generated:
        expected.append([runner, str(traces[0])])
    if checked:
        expected.append([runner, *RECEIPT_CASES])
    invoked = [json.loads(line) for line in marker.read_text().splitlines()]
    require(sorted(invoked) == sorted(expected), f"{invoked=}\n{expected=}\n{shown(r)}")
    return r, run


def p16(lab: Lab) -> None:
    project = receipt_project(lab, "p16")
    receipt_cases(project)
    files(project, {
        ".gitignore": "cases/ignored.itf.json\n",
        "cases/ignored.itf.json": "{",
        "cases/skip.itf.json": "{",
        "tools/main.odin": "package main\nmain :: proc() {}\n",
    })
    config = receipt_config()
    config["traces"] = {"cases": RECEIPT_REPLAY}
    config["skip"] = {"cases/skip.itf.json": "deliberately invalid trace"}
    write(project / "raven.json", json.dumps(config))
    r = lab.fake_run(["verify", "--list"], project, extra={
        "PATH": f"{lab.fakes}{os.pathsep}{lab.env['PATH']}",
        "RAVEN_BUILD_ROOT": str(project.parent / "list-builds"),
    })
    require(r.returncode == 0 and inventory(r) == [
        f"build        {RECEIPT_REPLAY}",
        f"model        {RECEIPT_MODEL} (simulate 2x2)",
        f"replay       {RECEIPT_REPLAY} ({RECEIPT_MODEL})",
        f"replay       {RECEIPT_REPLAY} (2 checked-in traces)",
        "skipped      cases/skip.itf.json: deliberately invalid trace",
    ] and "4 parts, 1 skipped, 0 unresolved" in r.stdout, shown(r))
    require(not work(project) and not any((project / name).exists() for name in (
        RECEIPT_MARKER, ".raven", "_apalache-out", "../list-builds"
    )), "verify --list ran a tool or wrote build storage")

    receipt_run(lab, project, RECEIPT_REPLAY, generated=True, checked=True)
    wrong = RECEIPT_CASES[1]
    write(project / wrong, RECEIPT_ITF.replace('"0"', '"9"'))
    r, _ = receipt_run(lab, project, "cases", generated=False, checked=True, status=1)
    label = f"replay {RECEIPT_REPLAY}"
    require(f"failed {label}: exit 7," in r.stdout, shown(r))
    require(f"receipt wrong x: {wrong}\n" in logs(project, r).get(label, ""), shown(r))
    write(project / wrong, RECEIPT_ITF)
    receipt_run(lab, project, "cases", generated=False, checked=True)

    config["replays"][RECEIPT_REPLAY]["flags"].append("-define:FAIL_AFTER_DECODE=true")
    write(project / "raven.json", json.dumps(config))
    r, _ = receipt_run(lab, project, RECEIPT_MODEL, generated=True, checked=False, status=1)
    require(f"failed {label}: exit 13," in r.stdout, shown(r))
    require("receipt deliberate failure after decode\n" in logs(project, r).get(label, ""), shown(r))


def rejected_replay(lab: Lab, project: Path, config: dict, diagnostic: str,
                    operand: str = ".", extra_diagnostic: str = "", exact: bool = False) -> None:
    write(project / "raven.json", json.dumps(config))
    for args in (["verify", "--list"], ["verify", operand]):
        r = lab.fake_run(args, project)
        require(r.returncode == 2 and diagnostic in r.stderr and extra_diagnostic in r.stderr, shown(r))
        if exact:
            require(r.stderr == f"raven: raven.json: {diagnostic}\n", shown(r))
        require(not r.stdout and not calls(project) and not (project / ".raven").exists(), shown(r))
        require(not (project / RECEIPT_MARKER).exists(), "a rejected replay ran")


def receipt_registration(lab: Lab) -> None:
    runner, machine = RECEIPT_REPLAY, RECEIPT_MODEL
    no_program = f"{runner}: replays names no replay program"

    project = receipt_project(lab, "p17 trace routing only")
    receipt_cases(project)
    rejected_replay(lab, project, {"version": 1, "traces": {"cases": runner}},
                    f"{RECEIPT_CASES[0]}: traces names no replay program: {runner}",
                    extra_diagnostic=f"{RECEIPT_CASES[1]}: traces names no replay program: {runner}")

    nearby = runner + "/nearby.qnt"
    source = RECEIPT_RUNNER + "// " + nearby + "\n"
    project = receipt_project(lab, "p17 no opt-in", source)
    r = lab.fake_run(["verify", "--list", runner], project)
    require(r.returncode == 1 and f"nothing to verify under {runner}" in r.stderr and not calls(project), shown(r))
    (project / machine).unlink()
    write(project / nearby, model("nearby"))
    r = lab.fake_run(["verify", "--list"], project)
    require(r.returncode == 0 and inventory(r) == [f"model        {nearby} (simulate 1000x60)"]
            and not work(project), shown(r))
    write(project / runner / "unmapped.itf.json", RECEIPT_ITF)
    r = lab.fake_run(["verify", "--list"], project)
    require(r.returncode == 1 and inventory(r) == [
        f"model        {nearby} (simulate 1000x60)",
        f"unresolved   {runner}: traces that no replay program is known for; say it under traces in raven.json",
    ] and not work(project), shown(r))

    for entry in ({}, {"flags": [RECEIPT_DEFINE]}, {"models": []}):
        project = receipt_project(lab, "p17 empty opt-in", source)
        write(project / nearby, model("nearby"))
        rejected_replay(lab, project, {"version": 1, "replays": {runner: entry}}, no_program)

    main = f"{runner}/main.odin"
    lookalike = 'package receipt\n// package main\nlabel :: "package main"\n'
    for name, path, source, ignored, skipped in (
        ("library", "main.odin", "package receipt\n", "", ""),
        ("lookalike", "main.odin", lookalike, "", ""),
        ("test only", "main_test.odin", RECEIPT_RUNNER, "", ""),
        ("ignored main", "main.odin", RECEIPT_RUNNER, main, ""),
        ("skipped main", "main.odin", RECEIPT_RUNNER, "", main),
        ("skipped directory", "main.odin", RECEIPT_RUNNER, "", runner),
        ("nested main", "nested/main.odin", RECEIPT_RUNNER, "", ""),
        ("empty directory", "", "", "", ""),
    ):
        project = receipt_project(lab, f"p17 {name}", source, path or "main.odin")
        if not path:
            (project / main).unlink()
        config = receipt_config()
        if ignored:
            write(project / ".gitignore", ignored + "\n")
        if skipped:
            config["skip"] = {skipped: "registration boundary"}
        rejected_replay(lab, project, config, no_program)

    project = receipt_project(lab, "p17 invalid paths")
    for replay, model_path, diagnostic in (
        ("missing", machine, "no such directory: missing"),
        (main, machine, f"no such directory: {main}"),
        (runner, "specs/missing.qnt", "no such file: specs/missing.qnt"),
        (runner, "specs", "no such file: specs"),
        (str(project / runner), machine, "not a path below the root"),
        (runner, "../receipt.qnt", "not a path below the root"),
        ("tests/../tests/web_editor/receipt_replay", machine, "not a path below the root"),
        (runner, str(project / machine), "not a path below the root"),
    ):
        config = {"version": 1, "replays": {replay: {"models": [model_path]}}}
        rejected_replay(lab, project, config, diagnostic)

    bad = "specs/bad.qnt"
    for name, source, ignored, skipped, models in (
        ("typecheck only", "module bad { val answer = 42 }\n", False, False, [bad]),
        ("ignored model", model("bad"), True, False, [bad]),
        ("skipped model", model("bad"), False, True, [bad]),
        ("partly valid models", "module bad { val answer = 42 }\n", False, False, [machine, bad]),
    ):
        project = receipt_project(lab, f"p17 {name}")
        write(project / bad, source)
        config = receipt_config()
        config["replays"][runner]["models"] = models
        if ignored:
            write(project / ".gitignore", bad + "\n")
        if skipped:
            config["skip"] = {bad: "registration boundary"}
        receipt_cases(project)
        config["traces"] = {"cases": runner}
        rejected_replay(lab, project, config, f"{runner}: replays names no state machine: {bad}",
                        operand=machine, exact=True)

    project = receipt_project(lab, "p17 invalid fields")
    (project / "cases").mkdir()
    for fields, diagnostic in (
        ({"traces": {"cases": runner}}, "traces names no checked-in trace"),
        ({"replays": {runner: {"models": [machine], "command": "ignored"}}}, 'unknown key "command"'),
        ({"replays": {runner: {"models": machine}}}, "expected an array of strings"),
    ):
        rejected_replay(lab, project, receipt_config() | fields, diagnostic)

    project = receipt_project(lab, "p17 imports only in tests")
    write(project / runner / "import_test.odin", RUNNER)
    skip = f"skipped      {runner}: imports quint-odin but is no program; raven verify runs no odin test"
    model_row = f"model        {machine} (simulate 2x2)"
    plan = [f"build        {runner}", model_row, f"replay       {runner} ({machine})"]
    config = receipt_config()
    for entry, expected in (({}, [model_row, skip]), (config["replays"], plan)):
        write(project / "raven.json", json.dumps(config | {"replays": entry}))
        r = lab.fake_run(["verify", "--list"], project)
        require(r.returncode == 0 and inventory(r) == expected and not work(project), shown(r))

    project = receipt_project(lab, "p17 implicit import", RUNNER + f"// {machine}\n")
    write(project / "lib/decoder.odin", RUNNER.replace("package main", "package decoder"))
    library_skip = skip.replace(runner, "lib")
    for entry in ({}, {runner: {"flags": [RECEIPT_DEFINE]}}, config["replays"]):
        write(project / "raven.json", json.dumps(config | {"replays": entry}))
        r = lab.fake_run(["verify", "--list"], project)
        require(r.returncode == 0 and inventory(r) == [*plan, library_skip] and not work(project), shown(r))


def receipt_selection(lab: Lab) -> None:
    runner, machine = RECEIPT_REPLAY, RECEIPT_MODEL
    other_model = "specs/return_items.qnt"
    foreign_runner, foreign_model = "tools/foreign_replay", "specs/foreign.qnt"
    foreign_trace = "foreign/input.itf.json"
    project = receipt_project(lab, "p17 selection")
    files(project, {
        other_model: model("return_items"),
        foreign_model: model("foreign"),
        f"{foreign_runner}/main.odin": RECEIPT_RUNNER,
        foreign_trace: RECEIPT_ITF,
    })
    receipt_cases(project)
    config = receipt_config()
    config["models"].update({other_model: SMALL_SIMULATION, foreign_model: SMALL_SIMULATION})
    config["replays"][runner]["models"].append(other_model)
    config["replays"][foreign_runner] = {"models": [foreign_model], "flags": ["-define:FOREIGN=true"]}
    config["traces"] = {"cases": runner, "foreign": foreign_runner}
    write(project / "raven.json", json.dumps(config))
    env_define = "-define:ENVIRONMENT=true"

    for operand, package, models, checked in (
        (runner, runner, [machine, other_model], RECEIPT_CASES),
        (machine, runner, [machine], []),
        ("cases", runner, [], RECEIPT_CASES),
        (RECEIPT_CASES[0], runner, [], RECEIPT_CASES),
        (foreign_runner, foreign_runner, [foreign_model], [foreign_trace]),
    ):
        expected = [f"build        {package}"]
        expected.extend(f"model        {m} (simulate 2x2)" for m in models)
        expected.extend(f"replay       {package} ({m})" for m in models)
        if checked:
            description = "2 checked-in traces" if len(checked) == 2 else "1 checked-in trace"
            expected.append(f"replay       {package} ({description})")
        r = lab.fake_run(["verify", "--list", operand], project)
        require(r.returncode == 0 and inventory(r) == expected and not work(project), shown(r))

        r = lab.fake_run(["verify", "--jobs", "1", operand], project, extra={
            "RAVEN_ODIN_FLAGS": env_define, "RAVEN_KEEP_TEST_SCRATCH": "1",
        })
        require(r.returncode == 0, shown(r))
        builds = [c["args"] for c in calls(project, "odin") if c["args"][:1] == ["build"]]
        require(len(builds) == 1 and builds[0][2].startswith("-out:"), str(builds))
        out = builds[0][2][5:]
        require(builds[0] == ["build", package, f"-out:{out}", "-o:none", ATTRIBUTE,
                              env_define, PROJECT_DEFINE, *config["replays"][package]["flags"]], str(builds))
        require((project / out).is_file(), out)
        generated = [c["args"] for c in calls(project, "quint") if "--out-itf" in c["args"]]
        require([a[1] for a in generated] == models, str(generated))
        groups = []
        for args in generated:
            path = args[args.index("--out-itf") + 1].replace("{seq}", "0")
            require((project / path).is_file(), path)
            groups.append([path])
        require(len({group[0] for group in groups}) == len(models), str(groups))
        if checked:
            groups.append(checked)
        invocations = [[c["program"], *c["args"]] for c in calls(project, "runner")]
        require(sorted(invocations) == sorted([[out, *group] for group in groups]),
                f"{invocations=}\n{out=}\n{groups=}\n{shown(r)}")


def p17(lab: Lab) -> None:
    receipt_registration(lab)
    receipt_selection(lab)


def p19(lab: Lab) -> None:
    project = receipt_project(lab, "p19 imported replay harness")
    machine = RECEIPT_MODEL
    library = project / "specs/receipt_machine.qnt"
    write(project / machine, 'module receipt_harness { import receipt_machine.* from "./receipt_machine" }\n')
    config = receipt_config()
    entry = config["models"][machine]
    entry.update(main="receipt_harness", init="boot", step="stay", verify=["checked"], refute=["neverZero"])

    for expression, exit_code, verdict in (
        ("[0][x] == 0", 0, "holds checked: veil, 1 state"),
        ("x != 0", 1, "violated checked: veil"),
        ("[0][x + 1] == 0", 3, "undefined value (nth in checked)"),
    ):
        write(library, f"""module receipt_machine {{
  var x: int
  action boot = x' = 0
  action stay = x' = x
  invariant checked = {expression}
  val simulationSafe = x == 0
  val neverZero = x != 0
}}
""")
        if exit_code:
            # Keep sampling valid so the check's verdict is independent of simulation.
            entry["invariant"] = "simulationSafe"
        write(project / "raven.json", json.dumps(config))
        r, run = receipt_run(lab, project, machine, generated=True, checked=False, status=int(exit_code != 0))
        check_path, = run.glob("*-check/log.txt")
        refute_path, = run.glob("*-refute/log.txt")
        model_path, = run.glob("*-model/log.txt")
        check_log, refute_log, model_log = (path.read_text() for path in (check_path, refute_path, model_path))
        simulation = "simulationSafe" if exit_code else "checked"
        require(f"--main receipt_harness --init boot --step stay --invariant {simulation}" in model_log, model_log)
        require("--backend rust" in model_log, model_log)
        require("violated neverZero: simulator" in refute_log, refute_log)
        require(verdict in check_log, check_log)
        if exit_code:
            require(f"failed check {machine}: exit {exit_code}, log " in r.stdout, shown(r))


def p20(lab: Lab) -> None:
    """A directly imported extraction is required under alternate filesystem spellings."""
    project = lab.project("p20 import aliases")
    ready = lab.run(["init"], project)
    require(ready.returncode == 0, shown(ready))
    source = project / "src/f.odin"
    write(source, "package fixture\nf :: proc(x: i32) -> i32 { return x + 1 }\n")
    generated = "pkg/gen.qnt"
    (project / "pkg").mkdir()
    (project / "alias").symlink_to("pkg", target_is_directory=True)
    extract = lab.run(["ir", "extract-quint", "src", "-o", generated], project)
    require(extract.returncode == 0, shown(extract))
    harness = "consumer.qnt"
    write(project / "raven.json", json.dumps({"version": 1, "models": {
        harness: {"samples": 1, "steps": 2},
    }}))
    (project / "elsewhere/child").mkdir(parents=True)
    (project / "active").symlink_to("elsewhere/child", target_is_directory=True)
    aliases = ["./pkg/gen", "./alias/gen"]
    if (project / "pkg/GEN.qnt").exists():
        aliases.append("./pkg/GEN")
    else:
        write(project / "pkg/GEN.qnt", "module independent {}\n")
        write(project / harness, 'module consumer { import independent.* from "./pkg/GEN" }\n')
        listed = lab.run(["verify", "--list", harness], project)
        require(listed.returncode == 0 and generated not in listed.stdout, shown(listed))
    aliases += ["/pkg/gen", "./active/../alias/gen"]

    for imported in aliases:
        write(project / harness, f"""module consumer {{
  import fixture.* from "{imported}"
  var x: int
  action init = x' = 0
  action step = x' = x
  invariant safe = not(f(x).fault) and f(x).ret == 1
}}
""")
        args = ["verify", "--jobs", "1", harness]
        original = source.read_text()
        clean = lab.run(args, project)
        require(clean.returncode == 0 and f"ok      model {harness}" in clean.stdout,
                shown(clean) + str(logs(project, clean)))
        source.write_text(original.replace("x + 1", "x + 2"))
        stale = lab.run(args, project)
        require(stale.returncode == 1 and f"failed extraction {generated}:" in stale.stdout and
                f"blocked model {harness}: needs extraction {generated}" in stale.stdout,
                f"import {imported!r}: {shown(stale)}")
        require(f"ok      extraction {generated}" in clean.stdout, shown(clean))
        source.unlink()
        missing = lab.run(["verify", "--list", harness], project)
        require(missing.returncode == 1 and
                f"unresolved   {generated}: its source is missing: src" in missing.stdout, shown(missing))
        source.write_text(original)

    source.write_text(original.replace("x + 1", "x + 2"))
    renewed = lab.run(["ir", "extract-quint", "--all", generated], project)
    require(renewed.returncode == 0, shown(renewed))
    violated = lab.run(args, project)
    require(violated.returncode == 1 and f"ok      extraction {generated}" in violated.stdout and
            "Invariant violated" in logs(project, violated).get(f"model {harness}", ""), shown(violated))


def p21(lab: Lab) -> None:
    """Decoder and checked-in replay selections inherit freshness from an aliased spec."""
    project = real_project(lab, "p21 manifest aliases")
    replay_dir = "examples/gate_controller/replay"
    manifest = f"{replay_dir}/raven.model.json"
    generated = "specs/extracted/gate_controller.qnt"
    spec = "specs/gate_controller_spec.qnt"
    source = project / "examples/gate_controller/gate_controller.odin"
    original = source.read_text()
    trace = "cases/gate.itf.json"
    saved_trace(lab, project, spec, trace)
    write(project / "raven.json", json.dumps(REAL_CONFIG | {"traces": {trace: replay_dir}}))
    (project / "alias").symlink_to("specs", target_is_directory=True)
    (project / "elsewhere/child").mkdir(parents=True)
    (project / "active").symlink_to("elsewhere/child", target_is_directory=True)
    aliased = spec.replace("specs/", "alias/")
    # The raw operand is readable through the symlink. Quint opens the normalized spec.
    write(project / "elsewhere" / aliased, "module unrelated {}\n")
    aliases = [aliased, f"active/../{aliased}"]
    upper = "specs/GATE_CONTROLLER_SPEC.qnt"
    if (project / upper).is_file():
        aliases.append(upper)

    config = json.loads((project / manifest).read_text())
    for alias in aliases:
        source.write_text(original)
        write(project / manifest, json.dumps(config | {"spec": alias}))
        renewed = lab.run(["quint", "codegen", "--all", manifest], project)
        require(renewed.returncode == 0, shown(renewed))
        require(f"from {alias}" in (project / replay_dir / "gate_types.gen.odin").read_text(),
                f"codegen did not preserve the manifest operand {alias}")
        clean = lab.run(["verify", "--jobs", "1", trace], project)
        require(clean.returncode == 0 and f"ok      replay {replay_dir}" in clean.stdout, shown(clean))

        source.write_text(original + "\n// The Odin source has changed.\n")
        for operand in (manifest, trace):
            stale = lab.run(["verify", "--jobs", "1", operand], project)
            require(stale.returncode == 1 and f"failed extraction {generated}:" in stale.stdout and
                    f"blocked codegen {manifest}: needs extraction {generated}" in stale.stdout,
                    shown(stale))
            if operand == trace:
                require(f"blocked build {replay_dir}: needs codegen {manifest}" in stale.stdout, shown(stale))
        source.unlink()
        for operand in (manifest, trace):
            missing = lab.run(["verify", "--list", operand], project)
            require(missing.returncode == 1 and
                    f"unresolved   {generated}: its source is missing:" in missing.stdout, shown(missing))


def p22(lab: Lab) -> None:
    """Direct Lean consumers require their own extraction and leave siblings independent."""
    project = lab.project("p22 lean import")
    ready = lab.run(["init"], project)
    require(ready.returncode == 0, shown(ready))
    sources = "package fixture\nf :: proc(x: i32) -> i32 { return x + 1 }\n"
    source = project / "src/f.odin"
    write(source, sources)
    proof = "proofs/Proof.lean"
    definitions = "proofs/Definitions.lean"
    sibling = "proofs/Sibling.lean"
    generated = "proofs/generated/Fixture.lean"
    files(project, {
        proof: "import generated.Fixture\ntheorem expected : Fixture.f 0 = 1 := by decide\n",
        definitions: "import generated.Fixture\ndef computed := Fixture.f 0\n",
        sibling: PROOF,
    })
    (project / generated).parent.mkdir()
    extract = lab.run(["ir", "extract-lean", "src", "-o", generated], project)
    require(extract.returncode == 0, shown(extract))
    clean = lab.run(["verify", "--jobs", "1", proof, definitions], project)
    require(clean.returncode == 0 and f"ok      proof {proof}" in clean.stdout and
            f"ok      definitions {definitions}" in clean.stdout, shown(clean))

    source.write_text(sources.replace("x + 1", "x + 2"))
    stale = lab.run(["verify", "--jobs", "1", proof, definitions, sibling], project)
    require(stale.returncode == 1 and f"failed extraction {generated}:" in stale.stdout and
            f"blocked proof {proof}: needs extraction {generated}" in stale.stdout and
            f"blocked definitions {definitions}: needs extraction {generated}" in stale.stdout and
            f"ok      proof {sibling}" in stale.stdout, shown(stale))
    source.unlink()
    for operand in (proof, definitions):
        missing = lab.run(["verify", "--list", operand], project)
        require(missing.returncode == 1 and
                f"unresolved   {generated}: its source is missing: src" in missing.stdout, shown(missing))
    source.write_text(sources.replace("x + 1", "x + 2"))
    renew = lab.run(["ir", "extract-lean", "--all", generated], project)
    require(renew.returncode == 0 and f"updated {generated}" in renew.stdout, shown(renew))
    rejected = lab.run(["verify", "--jobs", "1", proof], project)
    require(rejected.returncode == 1 and f"ok      extraction {generated}" in rejected.stdout and
            "Fixture.f 0 = 1\nis false" in logs(project, rejected).get(f"proof {proof}", ""), shown(rejected))


# ------------------------------------------------------------------ the model (P14)

def coverage() -> int:
    traces = sorted(Path(os.environ["RAVEN_TRACE_DIR"]).glob("*.itf.json"))
    value = lambda v: int(v["#bigint"]) if isinstance(v, dict) else v
    full = blocked = failed_end = clean_end = 0
    for path in traces:
        states = json.loads(path.read_text())["states"]
        rows = [[value(s[f"s{i}"]) for i in range(6)] for s in states]
        full += any(row.count(1) == 2 for row in rows)
        blocked += any(4 in row for row in rows)
        if all(v >= 2 for v in rows[-1]):
            if 3 in rows[-1]:
                failed_end += 1
            else:
                clean_end += 1
    print(f"traces={len(traces)} full={full} blocked={blocked} failed={failed_end} clean={clean_end}")
    return 0 if full and blocked and failed_end and clean_end else 1


def replay() -> int:
    env = dict(os.environ, RAVEN_RUNNER="tests/verify_schedule/replay")
    argv = [str(RAVEN), "quint", "test", MODEL, "safe", "200", "30", "42", "--after-replay", sys.executable, "-B", str(Path(__file__)), "coverage"]
    result = subprocess.run(argv, cwd=ROOT, env=env, timeout=TIMEOUT)
    if result.returncode:
        return result.returncode
    env["RAVEN_RUNNER"] = "tests/verify_order/replay"
    return subprocess.run([str(RAVEN), "quint", "test", "specs/verify_order.qnt", "safe", "200", "30", "42"],
                          cwd=ROOT, env=env, timeout=1800).returncode


# ------------------------------------------------------------------ mutation controls

PACKAGES = ["cli", "formal", "reuse", "support", "ir", "quint-odin", "lean-odin", "tests/parity_native/spec", "tests/verify_schedule"]


def mutant_tree(lab: Lab, name: str, file: str, old: str, new: str) -> Path:
    tree = Path(tempfile.mkdtemp(prefix=f"{name} ", dir=lab.scratch)) / "tree"
    for package in PACKAGES:
        shutil.copytree(ROOT / package, tree / package)
    r = lab.command([sys.executable, "-B", ROOT / "tests/replace_once.py", ROOT / file, tree / file, old, new], ROOT)
    require(r.returncode == 0, r.stderr)
    return tree


def odin(lab: Lab, argv: list, cwd: Path):
    return lab.command([lab.tools["odin"], *argv], cwd)


def unit_tests(lab: Lab, tree: Path, names: str):
    return odin(lab, ["test", "formal", "-o:none", "-out:unit", f"-define:ODIN_TEST_NAMES={names}", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"], tree)


def model_replay(lab: Lab, tree: Path):
    built = odin(lab, ["build", "tests/verify_schedule/replay", "-o:none", "-out:runner"], tree)
    require(built.returncode == 0, shown(built))
    traces = tree / "traces"
    traces.mkdir()
    made = lab.command([lab.tools["quint"], "run", ROOT / MODEL, "--backend", "rust", "--invariant", "safe", "--max-samples", "200", "--n-traces", "200", "--max-steps", "30", "--seed", "42", "--out-itf", traces / "{seq}.itf.json", "--verbosity", "1"], tree)
    require(made.returncode == 0, shown(made))
    return lab.command([tree / "runner", *sorted(traces.glob("*.itf.json"))], tree)


def binary(lab: Lab, tree: Path) -> Lab:
    built = odin(lab, ["build", "cli", "-o:none", "-out:raven"], tree)
    require(built.returncode == 0, shown(built))
    return lab.with_raven(tree / "raven")


def caught(case, lab: Lab, what: str, reason: str = "") -> None:
    try:
        case(lab)
    except Failed as error:
        if reason and reason not in str(error):
            raise Failed(f"{what} failed without the expected {reason!r} diagnostic: {error}") from error
        return
    raise Failed(f"the mutant passes {what}")


def schedule_mutant(lab: Lab, name: str, old: str, new: str) -> Path:
    tree = mutant_tree(lab, name, "formal/schedule.odin", old, new)
    r = unit_tests(lab, tree, "formal.f6_schedule_exhaustive")
    require(r.returncode != 0 and "f6_schedule_exhaustive" in r.stdout + r.stderr, shown(r))
    r = model_replay(lab, tree)
    require(r.returncode != 0 and ("model" in r.stderr or "step" in r.stderr.lower()), shown(r))
    return tree


SOURCE_EDITS = {
    'M1': ('formal/schedule.odin', 'if s.states[need] == .Failed || s.states[need] == .Blocked {', 'if s.states[need] == .Failed {'),
    'M2': ('formal/schedule.odin', 'if s.running >= s.jobs {return 0, false}', 'if false {return 0, false}'),
    'M3': ('formal/discover.odin', 'plan.unresolved = findings_in(w.unresolved[:], selection, w.allocator, required) or_return', 'plan.unresolved = nil'),
    'M4': ('cli/lean.odin', 'if same_bindings_text(checked_in, out, basename(bindings), generated) {return 0}', 'if true {return 0}'),
    'M5': ('cli/verify.odin', 'if failed > 0 || blocked > 0 || ', 'if results[len(results) - 1].state == .Failed || '),
    'M7': ('cli/verify_run_posix.odin', 'if empty {', 'if false && empty {'),
    'M9': ('cli/verify.odin', 'clamp(pool, 1, 64)', 'clamp(pool, 1, 4)'),
    'M8': ('formal/replay.odin', 'if s.kind == .Manifest && path_dir(s.path) == dir', 'if false && path_dir(s.path) == dir'),
}


def m1(lab: Lab) -> None:
    schedule_mutant(lab, "m1", *SOURCE_EDITS["M1"][1:])


def m2(lab: Lab) -> None:
    tree = schedule_mutant(lab, "m2", *SOURCE_EDITS["M2"][1:])
    caught(p6, binary(lab, tree), "P6", reason="overlapped")


def m3(lab: Lab) -> None:
    tree = mutant_tree(lab, "m3", *SOURCE_EDITS["M3"])
    r = unit_tests(lab, tree, "formal.f5_partition")
    require(r.returncode != 0 and "f5_partition" in r.stdout + r.stderr, shown(r))
    caught(p4, binary(lab, tree), "P4")


def m4(lab: Lab) -> None:
    tree = mutant_tree(lab, "m4", *SOURCE_EDITS["M4"])
    caught(p2, binary(lab, tree), "P2")


def m5(lab: Lab) -> None:
    tree = mutant_tree(lab, "m5", *SOURCE_EDITS["M5"])
    caught(p7, binary(lab, tree), "P7")


def m6(lab: Lab) -> None:
    for invariant in ("neverSettled", "neverBlocked", "neverFull"):
        r = lab.command([RAVEN, "quint", "refute", MODEL, invariant], ROOT, dict(os.environ))
        require(r.returncode == 0 and f"violated {invariant}:" in r.stdout, f"{invariant}: {shown(r)}")


def m7(lab: Lab) -> None:
    tree = mutant_tree(lab, "m7", *SOURCE_EDITS["M7"])
    caught(p15, binary(lab, tree), "P15")


def m8(lab: Lab) -> None:
    tree = mutant_tree(lab, "m8", *SOURCE_EDITS["M8"])
    r = unit_tests(lab, tree, "formal.f4_discovery")
    require(r.returncode != 0 and "f4_discovery" in r.stdout + r.stderr, shown(r))


def m9(lab: Lab) -> None:
    tree = mutant_tree(lab, "m9", *SOURCE_EDITS["M9"])
    control = binary(lab, tree)
    try:
        p6(control)
    except Failed as error:
        require("--jobs None, slots 6" in str(error) and "overlap: the pool never filled" in str(error), str(error))
        return
    raise Failed("the mutant passes P6")


def unchanged(lab: Lab) -> None:
    """The copies the mutants are made from pass what each mutant must fail."""
    tree = mutant_tree(lab, "control", "formal/schedule.odin", "jobs:    int,", "jobs:    int,")
    r = unit_tests(lab, tree, "formal.f4_discovery,formal.f5_partition,formal.f6_schedule_exhaustive")
    require(r.returncode == 0, shown(r))
    r = model_replay(lab, tree)
    require(r.returncode == 0, shown(r))
    control = binary(lab, tree)
    for case in (p4, p6, p7):
        case(control)


CASES = {f.__name__.upper(): f for f in (
    p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11, p12, p13, p15, p16, p17, p18, p19, p20, p21, p22,
)}
MUTANTS = {"M0": unchanged, **{f.__name__.upper(): f for f in (m1, m2, m3, m4, m5, m6, m7, m8, m9)}}


def run_cases(lab: Lab, cases: dict) -> list:
    def timed_case(name, case):
        start = time.monotonic()
        try:
            case(lab)
        finally:
            print(f"{name}: {time.monotonic() - start:.1f} s", flush=True)

    failures = []
    with futures.ThreadPoolExecutor(max_workers=WORKERS) as pool:
        running = {pool.submit(timed_case, name, case): name for name, case in cases.items()}
        for done in futures.as_completed(running):
            name = running[done]
            try:
                done.result()
                print(f"ok   {name}", flush=True)
            except Exception as error:
                failures.append(name)
                detail = str(error) if isinstance(error, Failed) else traceback.format_exc()
                print(f"FAIL {name}: {detail}", flush=True)
    return failures


def main(argv: list) -> int:
    os.chdir(ROOT)
    if argv[1:] == ["coverage"]:
        return coverage()
    if argv[1:] == ["replay"]:
        return replay()
    require(RAVEN.is_file(), f"{RAVEN} is missing; run mise run build:cli or set RAVEN_TEST_BINARY")
    named = argv[2:] if argv[1:2] == ["cases"] else None
    if named is None and len(argv) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    scratch = Path(tempfile.mkdtemp(prefix="project verify ", dir=ROOT / ".raven")).resolve()
    try:
        lab = Lab(scratch)
        if named is None:
            failures = run_cases(lab, CASES)
            failures += run_cases(lab, {"M6": m6})
            if not failures:
                def source_controls():
                    failures.extend(run_cases(lab, {"M0": unchanged}))
                    if not failures:
                        failures.extend(run_cases(lab, {key: MUTANTS[key] for key in SOURCE_EDITS}))

                gate("test:project-verify", len(CASES) + 1,
                     [Anchor(name, path, old) for name, (path, old, _) in SOURCE_EDITS.items()],
                     source_controls, root=ROOT)
        else:
            unknown = [n for n in named if n not in CASES and n not in MUTANTS]
            require(not unknown, f"unknown cases: {unknown}")
            if any(n in SOURCE_EDITS for n in named):
                require(controls(), "set ODIN_CHECK_CONTROLS=1 to run source controls")
            failures = run_cases(lab, {n: CASES.get(n) or MUTANTS[n] for n in named})
    finally:
        if os.environ.get("RAVEN_KEEP_TEST_SCRATCH") != "1":
            shutil.rmtree(scratch, ignore_errors=True)
        else:
            print(f"kept {scratch}")
    if failures:
        print(f"FAILED: {' '.join(sorted(failures))}")
        return 1
    print("project verify: all cases passed")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
