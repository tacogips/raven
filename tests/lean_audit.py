"""Acceptance cases and source controls from docs/migration/raven-lean-audit.md."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, ExitStack
import fcntl
import itertools
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from fault_controls import Anchor, gate
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
RAVEN = ROOT / "bin/raven"
FIXTURES = ROOT / "tests/lean_audit"
BRIDGE = ROOT / "tests/adversarial/bridge/fixtures"
NEGATIVE = ROOT / "tests/lean_negative"
SPEC = ROOT / "specs/verify_slots.qnt"
QUEUE_TRACE = ROOT / "tests/regression/verify-slots-oldest-ticket.itf.json"
TIMEOUT = 1800
GOOD = "theorem valid : True := True.intro\n"
SLOT_REPLAY = "tests/lean_audit/replay"
REAL_LEAN = None
UNIT_SETUP = {
    "formal": "schedule_ready_agrees_with_next",
    "reuse": "verify_slot_defaults,verify_slot_older_ticket,verify_slot_release_inherited",
}


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def wait_for(predicate, description, timeout=120):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.02)
    raise AssertionError(f"timed out waiting for {description}")


def put(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(data)
    return path


def script(path, code):
    put(path, "#!/usr/bin/env python3\n" + code)
    path.chmod(0o755)
    return path


LEAN_SHIM = """
import json, os, resource, sys
from pathlib import Path

args = sys.argv[1:]
with open(os.environ["LEAN_LOG"], "a") as log:
    log.write(json.dumps(args) + "\\n")
if "-c" in args and os.environ.get("AUDIT_FAIL_SIZE"):
    resource.setrlimit(resource.RLIMIT_FSIZE, (150000, 150000))
os.execv(%r, [%r, *args])
"""


LEANC_SHIM = """
import os, signal, sys, time
from pathlib import Path

args = sys.argv[1:]
with open(os.environ["LEANC_LOG"], "a") as log:
    log.write("compile\\n")
control = Path(os.environ["CONTROL"])
if os.environ.get("HOLD_LEANC"):
    deadline = time.monotonic() + 1800
    while not (control / "release-leanc").exists() and time.monotonic() < deadline:
        time.sleep(.02)
mode = os.environ.get("LEANC_MODE", "")
if mode == "fail":
    sys.exit(1)
if mode in ("crash", "audit-crash"):
    out = Path(args[args.index("-o") + 1])
    ready = 'if sys.argv[1:] == ["--ready"]:\\n    print("raven-lean-audit 1")\\n    sys.exit(0)\\n'
    out.write_text("#!/usr/bin/env python3\\nimport os, signal, sys\\n"
                   + (ready if mode == "audit-crash" else "")
                   + "os.kill(os.getpid(), signal.SIGTERM)\\n")
    out.chmod(0o755)
    sys.exit(0)
os.execv(%r, [%r, *args])
"""


SLOT_LEAN = """
import json, os, sys, time
from pathlib import Path

args = sys.argv[1:]
name = Path(args[-1]).stem if args else ""
c = Path(os.environ["CONTROL"])
if args == ["--version"]:
    print("slot-test Lean")
elif args[:1] == ["--run"]:
    Path(args[-1]).write_text(json.dumps({"declarations": 1, "theorems": 1, "problems": [], "exports": []}))
elif name.startswith("P"):
    with (c / "events").open("a") as log:
        log.write("start " + name + "\\n")
    (c / ("started-" + name)).write_text(str(os.getpid()))
    if (c / ("hold-" + name)).exists():
        deadline = time.monotonic() + 1800
        while not (c / ("end-" + name)).exists():
            if time.monotonic() > deadline:
                sys.exit(97)
            time.sleep(.02)
    with (c / "events").open("a") as log:
        log.write("end " + name + "\\n")
if "-o" in args:
    Path(args[args.index("-o") + 1]).write_text("olean")
"""


# The same replay part starts the nested run in the normal and inherited-slot tests.
NESTED_REPLAY = """
import os, subprocess, sys, time
from pathlib import Path

if Path(sys.argv[0]).name == "odin":
    if sys.argv[1:] == ["version"]:
        print("fake Odin 1")
    for arg in sys.argv[1:]:
        if arg.startswith("-out:"):
            target = Path(arg[5:])
            target.write_bytes(Path(__file__).read_bytes())
            target.chmod(0o755)
else:
    args = [os.environ["TEST_RAVEN"], "verify", "--fresh", "--jobs", "4", "."]
    with subprocess.Popen(args, cwd=os.environ["NESTED_PROJECT"]) as child:
        deadline = time.monotonic() + 1800
        abort = Path(os.environ["CONTROL"]) / "abort-nested"
        while child.poll() is None:
            if abort.exists() or time.monotonic() >= deadline:
                child.kill()
                break
            time.sleep(.02)
        status = child.wait(timeout=1800)
    sys.exit(0 if status == 0 else 1)
"""


class Lab:
    def __init__(self, directory, *, binary=RAVEN, lean=None):
        self.dir = directory
        self.dir.mkdir(parents=True, exist_ok=True)
        self.project = self.dir / "project"
        self.project.mkdir()
        self.cache = self.dir / "programs"
        self.slots = self.dir / "slots"
        self.control = self.dir / "controls"
        self.control.mkdir()
        self.home = self.dir / "home"
        self.home.mkdir()
        self.lean = lean or REAL_LEAN
        self.binary = binary
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("RAVEN_") and k not in
                    ("LEAN_PATH", "LEAN_SYSROOT", "LEAN_CC")}
        self.env.update(HOME=str(self.home), RAVEN_BUILD_ROOT=str(self.dir / "builds"),
                        RAVEN_TOOL_LEAN=str(self.lean), RAVEN_LEAN_AUDIT_DIR=str(self.cache),
                        RAVEN_VERIFY_SLOT_DIR=str(self.slots), RAVEN_VERIFY_SLOTS="2",
                        CONTROL=str(self.control), LEAN_LOG=str(self.dir / "lean.log"),
                        LEANC_LOG=str(self.dir / "leanc.log"),
                        TEST_RAVEN=str(binary),
                        PATH=os.pathsep.join((str(Path(sys.executable).parent), str(self.lean.parent), self.env["PATH"])))
        self.sequence = itertools.count()

    def shim(self, name, compiler=False):
        root = self.dir / name
        shim = script(root / "bin/lean", LEAN_SHIM % (str(self.lean), str(self.lean)))
        if compiler:
            (root / "lib").symlink_to(self.lean.parent.parent / "lib", target_is_directory=True)
            leanc = str(self.lean.with_name("leanc"))
            script(shim.with_name("leanc"), LEANC_SHIM % (leanc, leanc))
        return str(shim)

    def command(self, args, *, env=None, cwd=None):
        cwd = cwd or self.project
        env = self.env if env is None else env
        result = subprocess.run(args, cwd=cwd, env=env, text=True, capture_output=True, timeout=TIMEOUT)
        log = self.dir / f"command-{next(self.sequence):04}.log"
        log.write_text(f"{args!r}\nexit {result.returncode}\n{result.stdout}{result.stderr}")
        return result

    def audit(self, path, *, env=None, binary=None):
        return self.command([binary or self.binary, "lean", "audit-file", "defs", path], env=env)

    def precompile(self, path, *, env=None):
        env = self.env if env is None else env
        result = self.command([self.lean, f"--root={path.parent}", "-o", path.with_suffix(".olean"), path], env=env)
        check(result, 0)

    def programs(self):
        return sorted(self.cache.glob("v1/objects/*/raven-audit"))

    def audits(self):
        path = Path(self.env["LEAN_LOG"])
        return sum(json.loads(line)[:1] == ["--run"] for line in path.read_text().splitlines()) if path.exists() else 0

    def build_count(self):
        path = Path(self.env["LEANC_LOG"])
        return len(path.read_text().splitlines()) if path.exists() else 0

    @contextmanager
    def running(self, args, *, cwd=None, env=None):
        path = self.dir / f"child-{next(self.sequence):04}.log"
        with path.open("w") as log, subprocess.Popen(args, cwd=cwd or self.project, env=env or self.env,
                                                   stdout=log, stderr=subprocess.STDOUT) as p:
            try:
                yield p, path
            finally:
                if p.poll() is None:
                    for held in self.control.glob("hold-*"):
                        self.release(held.name.removeprefix("hold-"))
                    (self.control / "abort-nested").touch()
                    (self.control / "release-leanc").touch()
                status = p.wait(timeout=TIMEOUT)
                log.write(f"\nexit {status}\n")

    def verify(self, project=None, *, jobs=4, env=None, operands=(".",)):
        return self.running([self.binary, "verify", "--fresh", "--jobs", str(jobs), *operands],
                            cwd=project, env=env)

    def proofs(self, name, *parts):
        project = self.dir / name
        for part in parts:
            put(project / f"{part}.lean", GOOD)
        return project

    def gates(self, *parts):
        for part in parts:
            (self.control / f"hold-{part}").touch()

    def start(self, part, timeout=120, run=None):
        path = self.control / f"started-{part}"
        def started():
            if run is not None and run[0].poll() is not None and not path.is_file():
                raise AssertionError(f"{part} did not start:\n{run[1].read_text()}")
            return path.is_file() and path.stat().st_size > 0
        wait_for(started, part, timeout)
        return int(path.read_text())

    def release(self, part):
        (self.control / f"end-{part}").touch()

    def events(self):
        path = self.control / "events"
        return path.read_text().splitlines() if path.exists() else []

    def slot_env(self, count):
        fake = script(self.dir / "fake/lean", SLOT_LEAN)
        self.env.update(RAVEN_TOOL_LEAN=str(fake), RAVEN_VERIFY_SLOTS=str(count))
        return self.env


def check(result, status, reason=""):
    message = result.stdout + result.stderr
    require(result.returncode == status and reason in message,
            f"expected exit {status} and {reason!r}, got {result.returncode}\n{message}")


def ended(handle, status=0):
    process, log = handle
    actual = process.wait(timeout=TIMEOUT)
    text = log.read_text()
    require(actual == status, f"expected exit {status}, got {actual} in {log}\n{text}")
    return text


def both(lab, cases, extra=None, *, native_required=True):
    compiled = lab.shim("native", compiler=True)
    interpreted = lab.shim("interpreted")
    for path, status, reason in cases:
        before = lab.audits()
        env = dict(lab.env, **(extra or {}))
        fast = lab.audit(path, env=dict(env, RAVEN_TOOL_LEAN=compiled))
        if native_required:
            require(lab.audits() == before and bool(lab.programs()), f"compiled form did not run for {path}\n{fast.stderr}")
        before = lab.audits()
        slow = lab.audit(path, env=dict(env, RAVEN_TOOL_LEAN=interpreted))
        # Some fixtures fail compilation and never reach either audit.
        if "Lean failed while compiling" not in slow.stderr:
            require(lab.audits() == before+1, f"interpreted form did not run for {path}")
        if status is not None:
            check(fast, status, reason)
            check(slow, status, reason)
        def verdict(result):
            diagnostic = re.sub(r"/audit/run\.[^/]+/RavenAudited\.lean", "/audit/RavenAudited.lean", result.stderr)
            return result.returncode, result.stdout, diagnostic
        require(verdict(fast) == verdict(slow), f"forms disagree for {path}: {fast!r}, {slow!r}")


def l1(lab):
    reasons = {
        "CustomAxiom": "trustMe is a custom axiom",
        "Reduce": "native_decide",
        "UnsafeExport": "unsafe",
        "SkipKernel": "kernel rejected the module",
        "ImplBy": "is marked @[implemented_by fastClamp]",
    }
    deps = lab.project / "dependencies"
    deps.mkdir()
    env = dict(lab.env, LEAN_PATH=str(deps))
    helper = put(deps / "Helper.lean", (NEGATIVE / "imported/Helper.lean").read_text())
    lab.precompile(helper, env=env)
    cases = []
    for path in sorted([*NEGATIVE.rglob("*.lean"), *BRIDGE.glob("*.lean")]):
        reason = reasons.get(path.stem, "")
        cases.append((path, 1 if reason else None, reason))
    both(lab, cases, {"LEAN_PATH": str(deps)})


def l2(lab):
    both(lab, [(FIXTURES / (name + ".lean"), 1, reason) for name, reason in (
        ("Csimp", "slow_eq_fast takes part in @[csimp]"),
        ("ScopedCsimp", "slow_eq_fast takes part in @[csimp]"),
        ("Extern", "is marked @[extern]"),
        ("Sorry", "usesSorry depends on sorryAx"),
    )])


def l3(lab):
    deps = lab.project / "dependencies"
    deps.mkdir()
    env = dict(lab.env, LEAN_PATH=str(deps))
    first = put(deps / "First.lean", "module\npublic theorem collision : True := True.intro\n")
    bridge = put(deps / "Bridge.lean", "module\nimport First\n")
    lab.precompile(first, env=env)
    lab.precompile(bridge, env=env)
    cases = [
        (FIXTURES / "SplitGood.lean", 0, "definition audit ok"),
        (FIXTURES / "SplitBad.lean", 1, "skFalse"),
        (FIXTURES / "Duplicate.lean", 1, "collision"),
    ]
    for name, source, reason in (
        ("Good", (FIXTURES / "SplitGood.lean").read_text(), ""),
        ("Bad", (BRIDGE / "SkipKernel.lean").read_text() + "\ntheorem helper : True := trivial\n", "skFalse"),
        ("Split", (FIXTURES / "SplitBad.lean").read_text(), "skFalse"),
        ("DuplicateDep", (FIXTURES / "Duplicate.lean").read_text(), "collision"),
        ("Axiom", "axiom bad : False\ntheorem helper : True := trivial\n", "bad is a custom axiom"),
    ):
        module = put(deps / f"{name}.lean", source)
        lab.precompile(module, env=env)
        entry = put(lab.project / f"Entry{name}.lean", f"import {name}\ntheorem entry : True := helper\n")
        cases.append((entry, int(bool(reason)), reason))
    both(lab, cases, {"LEAN_PATH": str(deps)})


def l4(lab):
    both(lab, [(FIXTURES / "Forged.lean", 1, "forged is a custom axiom")])
    entry = put(lab.project / "RavenAudited.lean", GOOD)
    lab.precompile(entry)
    other = lab.project / "Different.olean"
    shutil.copyfile(entry.with_suffix(".olean"), other)
    env = dict(lab.env, RAVEN_AUDIT_LEAN_PATH=str(lab.project))
    for command in ([lab.programs()[0]], [lab.lean, "--run", ROOT / "lean-odin/Audit.lean"]):
        out = lab.project / "reject.json"
        result = lab.command([*command, "defs", other, "RavenAudited", out], env=env)
        check(result, 1, "entry artifact does not match module RavenAudited")
        require(not out.exists(), "mismatched artifact published a verdict")


def l5(lab):
    shadow = put(lab.project / "Lean.lean", "prelude\ndef shadow := Type\n")
    lab.precompile(shadow)
    good = put(lab.project / "Good.lean", GOOD)
    both(lab, [(good, 0, "definition audit ok"),
               (NEGATIVE / "CustomAxiom.lean", 1, "trustMe is a custom axiom")], {"LEAN_PATH": str(lab.project)})


def native_env(lab):
    return dict(lab.env, RAVEN_TOOL_LEAN=lab.shim("native", compiler=True))


def l6(lab):
    env = native_env(lab)
    check(lab.audit(BRIDGE / "Clean.lean", env=env), 0)
    require(lab.build_count() == 1 and lab.audits() == 0, "cold build did not use native executable")
    program, = lab.programs()
    content = program.read_bytes()
    times = program.stat()
    program.chmod(0o755)
    program.write_bytes(bytes([content[0] ^ 1]) + content[1:])
    os.utime(program, ns=(times.st_atime_ns, times.st_mtime_ns))
    check(lab.audit(NEGATIVE / "CustomAxiom.lean", env=env), 1, "trustMe is a custom axiom")
    require(lab.build_count() == 2 and lab.audits() == 0, "modified executable was used or not rebuilt")


def l8(lab):
    env = dict(native_env(lab), HOLD_LEANC="1")
    with lab.running([lab.binary, "lean", "audit-file", "defs", BRIDGE / "Clean.lean"], env=env) as first:
        release = lab.control / "release-leanc"
        try:
            wait_for(lambda: lab.build_count() == 1 or first[0].poll() is not None, "first leanc")
            require(lab.build_count() == 1, first[1].read_text())
            with lab.running([lab.binary, "lean", "audit-file", "defs", NEGATIVE / "CustomAxiom.lean"], env=env) as second:
                def second_compiling():
                    path = Path(lab.env["LEAN_LOG"])
                    return path.exists() and sum("-o" in json.loads(line) for line in path.read_text().splitlines()) >= 2
                wait_for(second_compiling, "second process compiling its proof")
                release.touch()
                require("definition audit ok" in ended(first), "clean verdict missing")
                require("trustMe is a custom axiom" in ended(second, 1), "rejected verdict missing")
        finally:
            release.touch()
    require(lab.build_count() == 1 and lab.audits() == 0, "two callers did not share one build")


def l9(lab):
    env = native_env(lab)
    cases = [("missing", lab.shim("missing")), ("fail", env["RAVEN_TOOL_LEAN"]),
             ("crash", env["RAVEN_TOOL_LEAN"]), ("audit-crash", env["RAVEN_TOOL_LEAN"])]
    before = 0
    for mode, lean in cases:
        selected = dict(env, RAVEN_TOOL_LEAN=lean, LEANC_MODE=mode,
                        RAVEN_LEAN_AUDIT_DIR=str(lab.cache / mode))
        good = lab.audit(BRIDGE / "Clean.lean", env=selected)
        bad = lab.audit(NEGATIVE / "CustomAxiom.lean", env=selected)
        check(good, 0, "definition audit ok")
        check(bad, 1, "trustMe is a custom axiom")
        require(lab.audits() == before+2, f"expected two fallbacks with leanc mode {mode}")
        if mode in ("fail", "crash"):
            require("cannot compile the Lean audit" in good.stderr, good.stderr)
        if mode == "missing":
            require(not good.stderr, good.stderr)
        before += 2


def l10(lab):
    env = native_env(lab)
    for good in (BRIDGE / "Clean.lean", NEGATIVE / "CustomAxiom.lean"):
        bad = good.stem != "Clean"
        result = lab.audit(good, env=dict(env, AUDIT_FAIL_SIZE="1"))
        check(result, int(bad), "cannot compile the Lean audit")
        require(not lab.programs(), "failed write published an executable")
    require(not any((lab.cache / "v1/work").iterdir()), "failed builds left work behind")
    check(lab.audit(BRIDGE / "Clean.lean", env=env), 0)
    require(bool(lab.programs()), "normal build did not recover after write failure")
    readonly = lab.dir / "readonly"
    readonly.mkdir(mode=0o555)
    try:
        for path in (readonly, "relative"):
            check(lab.audit(BRIDGE / "Clean.lean", env=dict(env, RAVEN_LEAN_AUDIT_DIR=str(path))),
                  0, "cannot compile the Lean audit")
    finally:
        readonly.chmod(0o755)


def project_with_imports(lab, bad=False):
    put(lab.project / "X.lean", "axiom bad : False\n" if bad else "def idX (x : Nat) := x\n")
    put(lab.project / "P.lean", "import X\n" + GOOD)
    put(lab.project / "Q.lean", "import X\ntheorem other : True := True.intro\n")
    return dict(lab.env, RAVEN_TOOL_LEAN=lab.shim("interpreted"), RAVEN_KEEP_TEST_SCRATCH="1")


def l11(lab):
    env = project_with_imports(lab)
    with lab.verify(env=env) as run:
        text = ended(run)
    require(all(f"ok      {kind} {name}.lean" in text for kind, name in
                (("definitions", "X"), ("proof", "P"), ("proof", "Q"))), text)
    require(lab.audits() == 3, f"expected 3 audits, saw {lab.audits()}")
    logs = [p.read_text() for p in Path(env["RAVEN_BUILD_ROOT"]).rglob("log.txt")]
    require(sum(log.count("definition audit ok: ./X.lean") for log in logs) == 1, str(logs))
    require(sum(log.count("verified import: X.lean") for log in logs) == 2, str(logs))
    require(not list(Path(env["RAVEN_BUILD_ROOT"]).rglob("audits")), "run kept its private result store")


def l12(lab):
    env = project_with_imports(lab, bad=True)
    with lab.verify(env=env) as run:
        text = ended(run, 1)
    require("definitions X.lean" in text, text)
    logs = [p.read_text() for p in Path(env["RAVEN_BUILD_ROOT"]).rglob("log.txt")]
    require(sum("bad is a custom axiom" in log for log in logs) == 3, str(logs))
    require(lab.audits() == 1, f"rejected X was audited {lab.audits()} times")
    # Use the same private result directory across commands to exercise revalidation.
    store = lab.dir / "result-store"
    store.mkdir()
    env.update(RAVEN_AUDIT_RESULTS=str(store), RAVEN_LEAN_SRC=str(lab.project),
               RAVEN_LEAN_OLEAN=str(lab.dir / "olean"))
    dependency = lab.project / "X.lean"
    dependency.write_text("def idX (x : Nat) := x\n")
    args = [lab.binary, "lean", "prove", "P.lean"]
    check(lab.command(args, env=env), 0)
    before = lab.audits()
    check(lab.command(args, env=env), 0)
    require(lab.audits() == before, "unchanged audit inputs missed the result store")
    dependency.write_text("def idX (x : Nat) := x + 1\n")
    check(lab.command(args, env=env), 0)
    require(lab.audits() == before+2, "changed dependency did not invalidate proof's audit")
    for result in store.iterdir():
        if result.is_file():
            data = result.read_bytes()
            result.write_bytes(data[:-1] + bytes([data[-1] ^ 1]))
    before = lab.audits()
    check(lab.command(args, env=env), 0)
    require(lab.audits() == before+2, "corrupt result did not require a new audit")


def l13(lab):
    put(lab.project / "Environment.lean", (FIXTURES / "Environment.lean").read_text())
    with lab.verify() as run:
        require("ok      proof Environment.lean" in ended(run), "proof did not run")


def s1(lab):
    env = lab.slot_env(2)
    first = lab.proofs("first", "P1", "P2")
    second = lab.proofs("second", "P3", "P4")
    lab.gates("P1", "P2", "P3", "P4")
    with lab.verify(first, env=env) as a, lab.verify(second, env=env) as b:
        wait_for(lambda: len(lab.events()) == 2, "two active parts")
        wait_for(lambda: bool(list(lab.slots.glob("ticket.*"))), "queued run")
        active = []
        for event in lab.events():
            _, name = event.split()
            active.append(name)
            lab.release(name)
        for name in {"P1", "P2", "P3", "P4"} - set(active):
            lab.start(name)
            lab.release(name)
        reports = ended(a) + ended(b)
    now = peak = 0
    for event in lab.events():
        now += 1 if event.startswith("start ") else -1
        peak = max(peak, now)
    require(now == 0 and peak == 2, str(lab.events()))
    require("waiting for one of 2 verification slots" in reports and "parts waited" in reports, reports)
    require(reports.count("ok      proof ") == 4, reports)


def s2(lab):
    env = lab.slot_env(1)
    names = [f"P{i:02}" for i in range(12)]
    first = lab.proofs("first", *names)
    late = lab.proofs("later", "PLate")
    lab.gates("P00")
    with lab.verify(first, jobs=1, env=env) as a:
        lab.start("P00")
        with lab.verify(late, jobs=1, env=env) as b:
            wait_for(lambda: bool(list(lab.slots.glob("ticket.*"))), "second run's ticket")
            # Freeze the late run between attempts, so it cannot claim the slot
            # before we observe whether the first run respected its ticket.
            with (lab.slots / "guard").open("rb") as guard:
                fcntl.flock(guard, fcntl.LOCK_EX)
                b[0].send_signal(signal.SIGSTOP)
            try:
                lab.release("P00")
                wait_for(lambda: len(list(lab.slots.glob("ticket.*"))) == 2 or "start P01" in lab.events(),
                         "first run's next attempt", 8)
                jumped = "start P01" in lab.events()
            finally:
                b[0].send_signal(signal.SIGCONT)
            ended(b)
        ended(a)
    starts = [event for event in lab.events() if event.startswith("start ")]
    return not jumped and starts.index("start PLate") <= 2


def s3(lab):
    env = lab.slot_env(1)
    holder = lab.proofs("holder", "PHold")
    queue = lab.proofs("queue", "PQueue")
    last = lab.proofs("last", "PLast")
    lab.gates("PHold")
    with lab.verify(holder, env=env) as a:
        lab.start("PHold")
        with lab.verify(queue, env=env) as b:
            wait_for(lambda: bool(list(lab.slots.glob("ticket.*"))), "queue ticket")
            b[0].kill()
            ended(b, -signal.SIGKILL)
        with lab.verify(last, env=env) as c:
            wait_for(lambda: len(list(lab.slots.glob("ticket.*"))) == 1, "live ticket after reclaim")
            a[0].kill()
            ended(a, -signal.SIGKILL)
            require("start PLast" not in lab.events(), "slot escaped while its child was still running")
            lab.release("PHold")
            ended(c)
    with (lab.slots / "slot.0").open("rb") as fd:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)


def nested(lab, count):
    env = lab.slot_env(count)
    odin = script(lab.dir / "fake/odin", NESTED_REPLAY)
    env.update(PATH=str(odin.parent) + os.pathsep + env["PATH"], RAVEN_TOOL_ODIN=str(odin))
    outer = lab.dir / "outer"
    put(outer / "r/main.odin", 'package main\nimport q "../quint-odin"\nmain :: proc() {}\n')
    put(outer / "r/trace.itf.json", '{"vars":["x"],"states":[]}')
    put(outer / "state.qnt", """module state {
  var x: int
  action init = x' = 0
  action step = x' = x
  val safe = true
}
""")
    put(outer / "raven.json", json.dumps({"version": 1, "replays": {"r": {"models": ["state.qnt"]}}}))
    inner = lab.proofs("inner", "PInnerA", "PInnerB")
    env["NESTED_PROJECT"] = str(inner)
    return outer, env


def s4(lab, limit=TIMEOUT):
    outer, env = nested(lab, 1)
    with lab.verify(outer, env=env, operands=("r/trace.itf.json",)) as run:
        try:
            run[0].wait(timeout=limit)
        except subprocess.TimeoutExpired:
            (lab.control / "abort-nested").touch()
            ended(run, 1)
            return False
        text = ended(run)
    require("ok      replay r" in text, text)
    require(lab.events() == ["start PInnerA", "end PInnerA", "start PInnerB", "end PInnerB"], str(lab.events()))
    return True


def s5(lab):
    env = lab.slot_env(1)
    holder = lab.proofs("holder", "PHold")
    waiter = lab.proofs("waiter", "PSuspended")
    next_run = lab.proofs("next", "PNext")
    lab.gates("PHold")
    with ExitStack() as stack:
        a = stack.enter_context(lab.verify(holder, env=env))
        lab.start("PHold")
        b = stack.enter_context(lab.verify(waiter, env=env))
        wait_for(lambda: len(list(lab.slots.glob("ticket.*"))) == 1, "suspended ticket")
        # Pause after the ticket has been written and the short guard has been released.
        with (lab.slots / "guard").open("rb") as guard:
            fcntl.flock(guard, fcntl.LOCK_EX)
            b[0].send_signal(signal.SIGSTOP)
        try:
            with lab.verify(next_run, env=env) as c:
                wait_for(lambda: len(list(lab.slots.glob("ticket.*"))) == 2, "successor ticket")
                start = time.monotonic()
                lab.release("PHold")
                ended(a)
                lab.start("PNext", 30)
                require(time.monotonic()-start >= 8, "a recently active queue ticket was skipped")
                ended(c)
        finally:
            b[0].send_signal(signal.SIGCONT)
        ended(b)


def s6(lab):
    env = lab.slot_env(1)
    project = lab.proofs("project-one", "PSlot")
    lab.slots.touch()
    with lab.verify(project, env=env) as run:
        require("running without the shared limit" in ended(run), "missing unavailable slot diagnostic")
    for value in ("0", "x", "1025"):
        result = lab.command([lab.binary, "verify", "."], cwd=project, env=dict(env, RAVEN_VERIFY_SLOTS=value))
        check(result, 2, "RAVEN_VERIFY_SLOTS must be an integer from 1 to 1024")
        require(not result.stdout, result.stdout)


def s7(lab):
    env = lab.slot_env(1)
    holder = lab.proofs("holder", "PHold")
    one = lab.proofs("one", "PWait")
    lab.gates("PHold")
    with lab.verify(holder, env=env) as a:
        lab.start("PHold")
        with lab.verify(one, env=env) as b:
            wait_for(lambda: bool(list(lab.slots.glob("ticket.*"))), "timed queue entry")
            time.sleep(3)
            lab.release("PHold")
            text = ended(b)
        ended(a)
    elapsed = re.search(r"ok +proof PWait.lean \(([0-9.]+) s\)", text)
    waited = re.search(r"parts waited ([0-9.]+) s", text)
    require(elapsed is not None and waited is not None and float(waited[1]) >= 2.9 and
            float(elapsed[1]) < float(waited[1]), text)


def s10(lab):
    outer, env = nested(lab, 2)
    holder = lab.proofs("holder", "PHold")
    next_run = lab.proofs("next", "PNext")
    lab.gates("PHold", "PInnerA", "PInnerB")
    with lab.verify(holder, env=env) as a:
        lab.start("PHold")
        with lab.verify(outer, env=env, operands=("r/trace.itf.json",)) as b:
            lab.start("PInnerA", run=b)
            wait_for(lambda: bool(list(lab.slots.glob("ticket.*"))), "inner run's ticket")
            lab.release("PInnerA")
            lab.start("PInnerB", run=b)
            clean_queue = not list(lab.slots.glob("ticket.*"))
            with lab.verify(next_run, env=env) as c:
                lab.release("PHold")
                ended(a)
                if clean_queue:
                    lab.start("PNext", 5)
                lab.release("PInnerB")
                ended(c)
            ended(b)
    return clean_queue


def s11(lab, replay):
    lab.slots.mkdir()
    path = lab.slots / "slot.0"
    path.touch()
    with path.open("rb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        with ExitStack() as stack:
            runs = [stack.enter_context(lab.running([replay, "--churn", lab.slots, "700"])) for _ in range(2)]
            for run in runs:
                ended(run)


def unit(lab, package, *, root=ROOT, status=0, names=None):
    odin = shutil.which("odin")
    flags = ["-vet", "-o:none", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
    check(lab.command([odin, "check", package, "-vet", "-no-entry-point"], cwd=root), 0)
    out = lab.dir / f"{package}-unit"
    selected = names or UNIT_SETUP[package]
    cmd = [odin, "test", package, *flags, "-keep-executable", f"-out:{out}", "--", f"-tests:{selected}"]
    result = lab.command(cmd, cwd=root)
    check(result, status, selected if status else "")
    require("No test found" not in result.stderr, result.stderr)
    return out


def build(lab, package, out, root=ROOT):
    odin = shutil.which("odin")
    check(lab.command([odin, "check", package, "-vet"], cwd=root), 0)
    check(lab.command([odin, "build", package, "-vet", "-o:none", f"-out:{out}"], cwd=root), 0)
    return out


QUINT_EVALUATOR = Path("rust-evaluator-v0.8.0/quint_evaluator")


def installed_quint_home():
    installed = Path(os.environ.get("QUINT_HOME") or Path.home() / ".quint")
    require(os.access(installed / QUINT_EVALUATOR, os.X_OK), "the installed Quint Rust evaluator is required")
    return installed


def traces(lab):
    out = lab.dir / "traces"
    out.mkdir()
    # Raven pins Quint 0.35.1, which requires this installed evaluator.
    installed = installed_quint_home()
    quint_home = lab.home / ".quint"
    (quint_home / QUINT_EVALUATOR.parent).mkdir(parents=True)
    shutil.copy2(installed / QUINT_EVALUATOR, quint_home / QUINT_EVALUATOR)
    result = lab.command([shutil.which("quint"), "run", SPEC, "--backend", "rust", "--invariant", "safe",
                          "--max-samples", "300", "--max-steps", "45", "--n-traces", "160", "--seed", "42",
                          "--out-itf", out / "{seq}.itf.json", "--verbosity", "1"],
                         env=dict(lab.env, QUINT_HOME=str(quint_home)))
    check(result, 0)
    paths = sorted(out.glob("*.itf.json"))
    require(len(paths) == 160, f"expected 160 replay traces, got {len(paths)}")
    return paths


def model(lab):
    env = dict(os.environ, QUINT_HOME=str(installed_quint_home()))
    result = lab.command([lab.binary, "quint", "verify", SPEC, "--invariant", "safe"], cwd=ROOT, env=env)
    check(result, 0, "holds safe: veil,")
    for name in ("neverFullQueue", "neverBoth", "neverFreeWithQueue"):
        result = lab.command([lab.binary, "quint", "refute", SPEC, name], cwd=ROOT, env=env)
        check(result, 0, f"violated {name}:")


def changed(lab, source, old, new, *, lean_only=False):
    tree = lab.dir / "tree"
    if lean_only:
        (tree / "lean-odin").mkdir(parents=True)
        shutil.copyfile(ROOT / source, tree / source)
    else:
        for folder in ("cli", "formal", "reuse", "support", "ir", "quint-odin", "lean-odin",
                       "tests/parity_native/spec", "tests/lean_audit/replay"):
            shutil.copytree(ROOT / folder, tree / folder, ignore=shutil.ignore_patterns("raven-boot"))
        (tree / ".raven").mkdir()
    path = tree / source
    text = path.read_text()
    require(text.count(old) == 1, f"mutation expression is not unique in {source}")
    path.write_text(text.replace(old, new, 1))
    return tree


LEAN_MUTATIONS = {
    1: ("if !allowed.contains c then return (true, seen)", "if !allowed.contains c then return (false, seen)",
        "Sorry", "usesSorry depends on sorryAx"),
    2: ("csimp := csimp.push (match e with | .global e => e | .scoped _ e => e)", "let _ := e",
        "Csimp", "slow_eq_fast takes part in @[csimp]"),
    3: ("if named && (start.find? thm.name).isNone then continue", "if named then continue",
        "Duplicate", "collision"),
}

KEY_MARKER = "if _, err := append(&key_parts, AUDIT_PROGRAM); err != nil {return {}}"
RESULT_MARKER = 'if root == "" || path_lexists(join_path(at.directory, path)) {return "", false}'
QUEUE_MARKER = "if status != .Got {return {}, status}"
NESTED_MARKER = 'if s.inherited != "" && !s.inherited_used {'
RELEASE_MARKER = "for flock(fd, 8) != 0 && posix.errno() == .EINTR {}"
LEAVE_MARKER = "reuse.slot_leave(&r.slots.pool)"
TICKET_MARKER = "if err == os.General_Error.Not_Exist {return .Got}"


def lean_mutation(lab, number):
    old, new, fixture, reason = LEAN_MUTATIONS[number]
    tree = changed(lab, "lean-odin/Audit.lean", old, new, lean_only=True)
    if number == 3:
        lab.env["LEAN_PATH"] = str(lab.project)
        lab.precompile(put(lab.project / "First.lean", "module\npublic theorem collision : True := True.intro\n"))
        lab.precompile(put(lab.project / "Bridge.lean", "module\nimport First\n"))
    result = lab.audit(FIXTURES / f"{fixture}.lean")
    check(result, 1, reason)
    artifact = put(lab.project / "RavenAudited.lean", (FIXTURES / f"{fixture}.lean").read_text())
    lab.precompile(artifact)
    source = tree / "lean-odin/Audit.lean"
    c_file, program = lab.dir / "audit.c", lab.dir / "audit"
    lib = lab.lean.parent.parent / "lib/lean"
    check(lab.command([lab.lean, f"--root={source.parent}", "-c", c_file, source],
                      env={k: v for k, v in lab.env.items() if k != "LEAN_PATH"}), 0)
    check(lab.command([lab.lean.with_name("leanc"), "-O1", "-o", program, c_file, "-lleanshared",
                       f"-L{lib}", f"-Wl,-rpath,{lib}"]), 0)
    out = lab.dir / "mutant.json"
    check(lab.command([program, "defs", artifact.with_suffix(".olean"), "RavenAudited", out],
                      env=dict(lab.env, RAVEN_AUDIT_LEAN_PATH=str(lab.project))), 0)
    problems = json.loads(out.read_text())["problems"]
    require(not problems, f"M{number} failed to suppress the intended rejection: {problems}")


def l7_m4(lab, mutate=True):
    verify = Lab(lab.dir / "proof-input")
    verify_env = native_env(verify)
    put(verify.project / "Entry.lean", GOOD)
    args = [verify.binary, "verify", "."]
    result = verify.command(args, env=verify_env)
    check(result, 0)
    require("1 ran, 0 reused" in result.stdout and verify.build_count() == 1, result.stdout)
    result = verify.command(args, env=verify_env)
    check(result, 0)
    require("0 ran, 1 reused" in result.stdout and verify.build_count() == 1, result.stdout)
    leanc = Path(verify_env["RAVEN_TOOL_LEAN"]).with_name("leanc")
    info = leanc.stat()
    os.utime(leanc, ns=(info.st_atime_ns, info.st_mtime_ns + 1_000_000_000))
    result = verify.command(args, env=verify_env)
    check(result, 0)
    require("1 ran, 0 reused" in result.stdout and verify.build_count() == 2, result.stdout)
    require(verify.audits() == 0, "proof input check did not use the compiled audit")

    env = native_env(lab)
    source = "lean-odin/Audit.lean"
    first = "/-- Whether an axiom"
    tree = changed(lab, source, first, "-- A different audit source identity.\n" + first)
    other = build(lab, "cli", lab.dir / "other-raven", root=tree)
    for binary in (lab.binary, other, lab.binary, other):
        check(lab.audit(BRIDGE / "Clean.lean", env=env, binary=binary), 0)
    require(lab.build_count() == 2 and lab.audits() == 0, "changed audit text did not get its own cache record")
    require(len(list((lab.cache / "v1").glob("[0-9a-f]" * 64))) == 2, "wrong number of audit keys")
    if not mutate:
        return
    caller = "cli/audit_program.odin"
    marker = KEY_MARKER
    for index, binary in enumerate((lab.binary, other)):
        mutant = Lab(lab.dir / f"key-mutant-{index}", binary=binary)
        mutated = changed(mutant, caller, marker, "")
        if index == 1:
            shutil.copyfile(tree / source, mutated / source)
        exe = build(mutant, "cli", mutant.dir / "raven", root=mutated)
        mutant.env.update(RAVEN_LEAN_AUDIT_DIR=str(lab.dir / "mutant-programs"),
                          RAVEN_TOOL_LEAN=env["RAVEN_TOOL_LEAN"], LEANC_LOG=env["LEANC_LOG"])
        check(mutant.audit(BRIDGE / "Clean.lean", binary=exe), 0)
    require(lab.build_count() == 3, "M4 did not cause the second audit text to reuse the first key")


def mutant_results(lab):
    l12(Lab(lab.dir / "baseline"))
    case = Lab(lab.dir / "mutant")
    path = "cli/audit_results.odin"
    old = RESULT_MARKER
    mutant = changed(case, path, old, old + "\n\t\t\tcontinue")
    case.binary = build(case, "cli", case.dir / "raven", root=mutant)
    try:
        l12(case)
    except AssertionError as err:
        require(str(err) == "changed dependency did not invalidate proof's audit", str(err))
    else:
        raise AssertionError("M5 survived")


def mutant_queue(lab):
    paths = traces(lab)
    runner = build(lab, SLOT_REPLAY, lab.dir / "baseline-replay")
    check(lab.command([runner, lab.dir, QUEUE_TRACE, *paths]), 0, "Replayed 161 traces")
    require(s2(Lab(lab.dir / "queue-baseline")), "M6 process baseline did not preserve order")
    mutant = changed(lab, "reuse/slots_posix.odin",
                     QUEUE_MARKER, "if status == .Failed {return {}, status}")
    runner = build(lab, SLOT_REPLAY, lab.dir / "mutant-replay", root=mutant)
    check(lab.command([runner, lab.dir, QUEUE_TRACE]), 1, "got Got, expected Waiting")
    check(lab.command([runner, lab.dir, *paths]), 1, "got Got, expected Waiting")
    binary = build(lab, "cli", lab.dir / "mutant-raven", root=mutant)
    require(not s2(Lab(lab.dir / "queue-mutant", binary=binary)), "M6 process control survived")


def mutant_nested(lab, number, check_slot, old, new):
    require(check_slot(Lab(lab.dir / "baseline")), f"M{number} baseline failed")
    case = Lab(lab.dir / "mutant")
    path = "cli/verify_slots_posix.odin" if number == 7 else "cli/verify_run_posix.odin"
    mutant = changed(case, path, old, new)
    case.binary = build(case, "cli", case.dir / "raven", root=mutant)
    case.env["TEST_RAVEN"] = str(case.binary)
    require(not check_slot(case), f"M{number} survived")


def mutant_unit(lab, baseline, name, old, new):
    require(baseline, f"{name} needs passing baseline unit tests")
    mutant = changed(lab, "reuse/slots_posix.odin", old, new)
    unit(lab, "reuse", root=mutant, status=1, names=name)

def main(args):
    global REAL_LEAN
    parser = argparse.ArgumentParser()
    parser.add_argument("--shared-units", action="store_true",
                        help="formal and reuse unit tests have passed as mise dependencies")
    parser.add_argument("cases", nargs="*")
    options = parser.parse_args(args)
    pinned = subprocess.run(["mise", "where", "github:leanprover/lean4"], cwd=ROOT,
                            capture_output=True, text=True, timeout=TIMEOUT, check=True)
    REAL_LEAN = Path(pinned.stdout.strip()) / "bin/lean"
    require(REAL_LEAN.is_file(), f"missing pinned Lean: {REAL_LEAN}")
    work = Path(tempfile.mkdtemp(prefix="lean-audit.", dir=ROOT / ".raven")).resolve()
    print(f"Logs and test products in {work}", flush=True)
    cases = options.cases
    selected = set(cases[1:] if cases[:1] == ["cases"] else cases)
    known = {"model", "mutants"} | {f"L{i}" for i in range(1, 14)} | {f"S{i}" for i in range(1, 12)} | {f"M{i}" for i in range(1, 11)}
    require(selected <= known, f"unknown cases: {sorted(selected - known)}")
    failures = []
    products = {}

    def run(name, proc):
        try:
            result = proc(Lab(work / name))
            require(result is not False, f"{name} failed")
            print(f"{name} passed", flush=True)
            return result
        except Exception as err:
            failures.append(name)
            print(f"{name} FAILED ({work / name}): {err}", file=sys.stderr, flush=True)

    light = {f"L{i}": globals()[f"l{i}"] for i in (1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 13)}
    with ThreadPoolExecutor(max_workers=3) as pool:
        work_items = [pool.submit(run, name, proc) for name, proc in light.items() if not selected or name in selected]
        for item in work_items:
            item.result()
    serial = {"L8": l8, "S1": s1, "S2": s2, "S3": s3, "S4": s4, "S5": s5, "S6": s6, "S7": s7, "S10": s10}
    for name, proc in serial.items():
        if not selected or name in selected:
            run(name, proc)
    if not selected or selected & {"S8", "S11", "mutants", "M8", "M10"}:
        for package in UNIT_SETUP:
            products[package] = options.shared_units or run(f"{package}-unit", lambda lab: unit(lab, package))
    if not selected or selected & {"S9", "S11", "model"}:
        replay = run("replay-build", lambda lab: build(lab, SLOT_REPLAY, lab.dir / "replay"))
        if replay is not None:
            if not selected or selected & {"S9", "model"}:
                run("S9", lambda lab: check(lab.command([replay, lab.dir, *traces(lab)]), 0, "Replayed 160 traces"))
            if not selected or "S11" in selected:
                run("S11", lambda lab: s11(lab, replay))
        if not selected or "model" in selected:
            run("model", model)
    controls = {
        "M1": lambda lab: lean_mutation(lab, 1),
        "M2": lambda lab: lean_mutation(lab, 2),
        "M3": lambda lab: lean_mutation(lab, 3),
        "M4": l7_m4,
        "M5": mutant_results,
        "M6": mutant_queue,
        "M7": lambda lab: mutant_nested(lab, 7, lambda case: s4(case, 60),
                                          NESTED_MARKER, 'if false {'),
        "M8": lambda lab: mutant_unit(lab, products.get("reuse"), "verify_slot_release_inherited",
                                        RELEASE_MARKER, "_ = fd"),
        "M9": lambda lab: mutant_nested(lab, 9, s10, LEAVE_MARKER, ""),
        "M10": lambda lab: mutant_unit(lab, products.get("reuse"), "verify_slot_older_ticket",
                                         TICKET_MARKER,
                                         "if err == os.General_Error.Not_Exist {return .Failed}"),
    }
    if not selected or ("L7" in selected and "M4" not in selected and "mutants" not in selected):
        run("L7", lambda lab: l7_m4(lab, mutate=False))

    def source_controls():
        for name, proc in controls.items():
            if not selected or "mutants" in selected or name in selected:
                run(name, proc)

    if selected:
        source_controls()
    elif not failures:
        anchors = [Anchor(f"M{n}", "lean-odin/Audit.lean", row[0]) for n, row in LEAN_MUTATIONS.items()]
        anchors += [
            Anchor("M4", "cli/audit_program.odin", KEY_MARKER),
            Anchor("M5", "cli/audit_results.odin", RESULT_MARKER),
            Anchor("M6", "reuse/slots_posix.odin", QUEUE_MARKER),
            Anchor("M7", "cli/verify_slots_posix.odin", NESTED_MARKER),
            Anchor("M8", "reuse/slots_posix.odin", RELEASE_MARKER),
            Anchor("M9", "cli/verify_run_posix.odin", LEAVE_MARKER),
            Anchor("M10", "reuse/slots_posix.odin", TICKET_MARKER),
        ]
        gate("test:lean-audit", len(light) + len(serial) + 1, anchors, source_controls, root=ROOT)
    if failures:
        print("Failed checks: " + ", ".join(failures), file=sys.stderr)
    return int(bool(failures))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
