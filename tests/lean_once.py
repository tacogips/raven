"""Acceptance and source controls for audited Lean artifacts and verify order."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import shutil
import subprocess
import sys
import time

from init_run import computed_output
from project_verify import real_tool
from scratch import Scratch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from fault_controls import Anchor, gate

TIMEOUT = 1800
BIN = ROOT / "bin/raven"
NAMES = {"M", "L", "P", "Q"}
GOOD = {
    "M": "private def helper : Nat := 1\ndef n : Nat := helper\n",
    "L": "import proofs.M\ntheorem l : True := True.intro\n",
    "P": "import proofs.L\ntheorem p : n = 1 := rfl\n",
    "Q": "import proofs.M\ntheorem q : True := True.intro\n",
}
SPLIT = "module\nprivate def helper : Nat := 1\npublic def n : Nat := helper\n"
SUFFIXES = {".olean", ".olean.server", ".olean.private", ".ir.sig", ".ir"}
HEADER = "raven-verify-times 1\n"
CHECKED = "verified import: proofs/"
HOLD = '''
from pathlib import Path
import json, os, sys, time
args = sys.argv[1:]
directory = Path(os.environ["LEAN_ONCE_CASE"])
if args and args[-1].endswith(".lean") and "--run" not in args and Path(args[-1]).name != "Audit.lean":
    with (directory / "commands").open("a") as log:
        log.write(json.dumps(args) + "\\n")
    if Path(args[-1]).name == "L.lean" and (directory / "hold").exists():
        (directory / "held").touch()
        deadline = time.monotonic() + 1800
        while not (directory / "resume").exists():
            if time.monotonic() >= deadline:
                sys.exit(97)
            time.sleep(.02)
os.execv(REAL, [REAL, *args])
'''


def signed(body):
    return body + "sum " + hashlib.sha256(body.encode()).hexdigest() + "\n"


def expect(condition, message):
    if not condition:
        raise AssertionError(message)


def shim_for(area, lean):
    shim = area / "toolchain/bin/lean"
    if not shim.exists():
        shim.parent.mkdir(parents=True)
        shim.write_text(f"#!{sys.executable}\nREAL = {str(lean)!r}\n" + HOLD)
        shim.chmod(0o755)
        (shim.parent.parent / "lib").symlink_to(lean.parent.parent / "lib")
        shim.with_name("leanc").symlink_to(lean.with_name("leanc"))
    return shim


class Lab:
    def __init__(self, area, name, binary=BIN):
        self.area = area / name
        self.area.mkdir()
        self.project = self.area / "project"
        self.project.mkdir()
        self.home = self.area / "home"
        self.home.mkdir()
        self.binary = binary
        self.real = Path(real_tool("lean")).resolve()
        shim = shim_for(area, self.real)
        self.env = {key: value for key, value in os.environ.items()
                    if not key.startswith(("RAVEN_", "LEAN_", "ELAN_"))}
        self.env.update(HOME=str(self.home), XDG_CONFIG_HOME=str(self.home / "config"),
                        RAVEN_BUILD_ROOT=str(self.area / "builds"),
                        RAVEN_KEEP_TEST_SCRATCH="1", RAVEN_TOOL_LEAN=str(shim),
                        RAVEN_LEAN_AUDIT_DIR=str(area / "compiled-audit"),
                        RAVEN_VERIFY_SLOT_DIR=str(self.area / "slots"), RAVEN_VERIFY_SLOTS="4",
                        LEAN_ONCE_CASE=str(self.area))
        self.output = computed_output(self.project, self.env["RAVEN_BUILD_ROOT"])
        self.store = self.output / "verify-store/v1"
        self.commands = self.area / "commands"

    def put(self, relative, text, base=None):
        path = (base or self.project) / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def files(self, **overrides):
        for name, text in (GOOD | overrides).items():
            self.put(f"proofs/{name}.lean", text)

    def call(self, argv, code=0, extra=None, executable=None):
        result = subprocess.run([executable or self.binary, *argv], cwd=self.project,
                                env=self.env | (extra or {}), text=True, capture_output=True, timeout=TIMEOUT)
        with (self.area / "calls.log").open("a") as log:
            print(repr(argv), "exit", result.returncode, result.stdout, result.stderr, sep="\n", file=log)
        expect(result.returncode == code,
               f"{argv} expected exit {code}, got {result.returncode}\n{result.stdout}\n{result.stderr}")
        return result.stdout

    def verify(self, code=0, fresh=False, jobs=4, extra=None):
        return self.call(["verify", *(["--fresh"] if fresh else []), "--jobs", str(jobs), "."], code, extra)

    def reset(self):
        self.commands.write_text("")

    def compiles(self):
        return [json.loads(line) for line in self.commands.read_text().splitlines()] if self.commands.exists() else []

    def counts(self):
        return Counter(Path(args[-1]).stem for args in self.compiles())

    def p_log(self):
        paths = sorted(self.output.glob("verify.*/*-proof/log.txt"), key=lambda p: p.stat().st_mtime_ns)
        return [log for path in paths if " lean prove proofs/P.lean" in (log := path.read_text())][-1]

    def latest_run(self):
        runs = list(self.output.glob("verify.*"))
        return max(runs, key=lambda p: p.stat().st_mtime_ns)

    def new_p(self):
        self.put("proofs/P.lean", GOOD["P"] + "\n-- changed P only\n")
        self.reset()

    def other_olean(self):
        # Same module identity and a different, valid definition.
        source = self.put("proofs/M.lean", GOOD["M"].replace(":= 1", ":= 2"), self.area / "replacement")
        olean = self.area / "replacement.olean"
        self.call([f"--root={source.parents[1]}", "-o", olean, source], executable=self.real)
        return olean.read_bytes()

    @contextmanager
    def held(self, code=0):
        (self.area / "hold").touch()
        release = self.area / "resume"
        path = self.area / "held-run.log"
        with path.open("w") as log:
            with subprocess.Popen([self.binary, "verify", "--fresh", "--jobs", "1", "."],
                                  cwd=self.project, env=self.env, stdout=log, stderr=subprocess.STDOUT) as child:
                try:
                    deadline = time.monotonic() + TIMEOUT
                    while not (self.area / "held").exists():
                        expect(child.poll() is None and time.monotonic() < deadline, path.read_text())
                        time.sleep(.02)
                    # L can enter Lean only after M's own part completed.
                    expect(re.search(r"ok +(definitions|proof) proofs/M\.lean", path.read_text()), path.read_text())
                    yield
                finally:
                    release.touch()
                    result = child.wait(timeout=TIMEOUT)
                    expect(result == code, f"held run exit {result}, expected {code}\n{path.read_text()}")


def o1(lab):
    lab.files()
    lab.verify(fresh=True)
    expect(lab.counts() == Counter(NAMES), f"expected one compile per file, got {lab.counts()}")


def o2(lab):
    lab.files(P=GOOD["P"] + "\n@[export raven_byte]\ndef byte (x : UInt8) : UInt8 := x\n")
    # Seed checked-in bindings with the same public command that users run.
    lab.call(["lean", "olean", "proofs/L.lean"])
    lab.call(["lean", "bindings", "proofs/P.lean"])
    lab.reset()
    lab.verify(fresh=True)
    expect(lab.counts() == Counter(["M", "L", "P", "Q", "P"]), str(lab.counts()))
    commands = [args for args in lab.compiles() if "-c" in args]
    expect(len(commands) == 1 and "-o" in commands[0] and "/source/proofs/P.lean" in commands[0][-1], str(commands))
    bindings = next(lab.output.glob("verify.*/*-bindings"))
    generated = bindings / "out/raven.c"
    direct = lab.area / "direct.c"
    lab.call(["-c", direct, "proofs/P.lean"], executable=lab.real,
             extra={"LEAN_PATH": str(lab.output / "olean")})
    expect(generated.read_bytes() == direct.read_bytes(), "combined compilation C output differs")


NEGATIVE = ROOT / "tests/lean_negative"
AUDIT = ROOT / "tests/lean_audit"
BRIDGE = ROOT / "tests/adversarial/bridge/fixtures"
BAD = {
    "warning": ("theorem warning (unused : Nat) : True := True.intro\n", "Variable name `unused` is not explicitly referenced"),
    "sorry": ((NEGATIVE / "Unfinished.lean").read_text(), "declaration uses `sorry`"),
    "axiom": ((NEGATIVE / "CustomAxiom.lean").read_text(), "custom axiom"),
    "native": ((NEGATIVE / "Reduce.lean").read_text(), "native_decide"),
    "csimp": ((AUDIT / "Csimp.lean").read_text(), "csimp"),
    "extern": ((AUDIT / "Extern.lean").read_text(), "extern"),
    "kernel": ((BRIDGE / "SkipKernel.lean").read_text(), "kernel rejected"),
}


def o3(lab, file, fixture):
    content, reason = BAD[fixture]
    if file == "M":
        lab.files(M=content + "\ndef n : Nat := 1\n")
    else:
        lab.files(P=content + "\ntheorem entry : True := True.intro\n")
    stdout = lab.verify(code=1, fresh=True)
    fails = re.findall(r"^FAIL +.* (proofs/\w.lean) \(", stdout, re.M)
    expected = {f"proofs/{name}.lean" for name in (NAMES if file == "M" else {"P"})}
    expect(set(fails) == expected and "blocked " not in stdout, stdout)
    logs = "\n".join(p.read_text() for p in lab.output.rglob("log.txt"))
    expect(reason in logs, f"missing {reason!r}\n{logs}")


def o4(lab):
    lab.put("a/L.lean", "private def helper := 1\ndef left := helper\n")
    lab.put("b/L.lean", "private def helper := 2\ndef right := helper\n")
    lab.put("P.lean", "import a.L\nimport b.L\ntheorem entry : left + right = 3 := rfl\n")
    lab.verify(fresh=True)
    expect(lab.counts() == Counter(["L", "L", "P"]), str(lab.counts()))


def o5(lab):
    lab.files()
    lab.verify()
    lab.put("proofs/M.lean", GOOD["M"].replace(":= 1", ":= 2"))
    lab.verify(code=1)
    expect("2" in lab.p_log() and "type mismatch" in lab.p_log().lower(), lab.p_log())


def o6(lab):
    lab.files()
    with lab.held(code=1):
        lab.put("proofs/M.lean", GOOD["M"].replace(":= 1", ":= 2"))
    expect(CHECKED + "M.lean" not in lab.p_log() and "type mismatch" in lab.p_log().lower(), lab.p_log())


def o7(lab):
    lab.files()
    lab.verify()
    lab.new_p()
    out = lab.verify()
    expect("1 ran, 3 reused" in out and lab.counts() == Counter(["P"]), out + str(lab.counts()))
    expect(lab.p_log().count(CHECKED) == 2, lab.p_log())


def o8(lab, damage):
    lab.files()
    lab.verify()
    source = next(lab.output.glob("verify.*/*-definitions/olean/proofs/M.olean"))
    data = source.read_bytes()
    stored = lab.store / "objects" / hashlib.sha256(b"olean\0" + data).hexdigest() / "olean"
    expect(stored.is_file(), f"no stored M at {stored}")
    stored.chmod(0o700)
    corrupt(stored, damage, lab.other_olean() if damage == "other" else b"")
    if stored.exists():
        stored.chmod(0o500)
    lab.new_p()
    out = lab.verify()
    expect("1 ran, 3 reused" in out and lab.counts() == Counter(["M", "L", "P"]), out + str(lab.counts()))


def corrupt(path, damage, replacement):
    data = path.read_bytes()
    if damage == "missing":
        path.unlink()
    elif damage == "bit":
        path.write_bytes(bytes([data[0] ^ 1]) + data[1:])
    elif damage == "cut":
        path.write_bytes(data[:len(data) // 2])
    else:
        path.write_bytes(replacement)


def o9(lab, damage):
    lab.files()
    replacement = lab.other_olean() if damage == "other" else b""
    with lab.held():
        artifact = next(lab.latest_run().glob("*-definitions/olean/proofs/M.olean"))
        corrupt(artifact, damage, replacement)
    expect("4 ran, 0 reused" in (lab.area / "held-run.log").read_text(), "unexpected reuse in fresh run")
    expect(CHECKED + "M.lean" not in lab.p_log() and lab.counts()["M"] >= 2, lab.p_log())

def o10(lab):
    lab.files()
    foreign = lab.area / "foreign/proofs/M.olean"
    foreign.parent.mkdir(parents=True)
    wrong = lab.other_olean()
    foreign.write_bytes(wrong)
    out = lab.verify(fresh=True, extra={"LEAN_PATH": str(foreign.parents[1])})
    expect("4 passed" in out and CHECKED not in lab.p_log(), lab.p_log())
    source = hashlib.sha256(GOOD["M"].encode()).hexdigest()
    olean = hashlib.sha256(wrong).hexdigest()
    manifest = lab.put("forged", signed(f"raven-lean-modules 1\nroot .\nmodule {source} {olean} proofs/M.lean\t{foreign}\n"),
                       lab.area)
    lab.reset()
    out = lab.verify(fresh=True, extra={"RAVEN_LEAN_VERIFIED": str(manifest)})
    expect("4 passed" in out and lab.counts() == Counter(NAMES), out + str(lab.counts()))


def o10_shadow(lab, proof):
    theorem = "theorem m : True := True.intro\n" if proof else ""
    lab.files(M="import Std\ndef n : Nat := shadowNumber\n" + theorem)
    shadow = lab.put("Std.lean", 'notation "shadowNumber" => (1 : Nat)\n')
    lab.put("raven.json", json.dumps({"version": 1, "lean": {"proofs/M.lean": {"root": "."}},
                                    "skip": {"Std.lean": "local toolchain shadow"}}))
    with lab.held(code=1):
        shadow.unlink()
    log = lab.p_log()
    expect(CHECKED + "M.lean" not in log and "Unknown identifier `shadowNumber`" in log, log)


def o11(lab):
    lab.files(M=SPLIT)
    lab.verify(fresh=True)
    expect(lab.counts()["M"] == 4, str(lab.counts()))
    expect(all(CHECKED + "M.lean" not in p.read_text() for p in lab.output.rglob("log.txt")), "split M was shared")
    split = next(lab.output.glob("verify.*/*-definitions/olean/proofs/M.olean"))
    digest = hashlib.sha256(b"olean\0" + split.read_bytes()).hexdigest()
    expect(not (lab.store / "objects" / digest / "olean").exists(), "split M stored")
    for file in (lab.project / "proofs").iterdir():
        file.unlink()
    lab.put("A.lean", "import B\ntheorem a : True := True.intro\n")
    lab.put("B.lean", "import A\ntheorem b : True := True.intro\n")
    out = lab.verify(code=1, fresh=True)
    expect(set(re.findall(r"^FAIL +proof (.*) \(", out, re.M)) == {"A.lean", "B.lean"}, out)


def o12(lab):
    lab.files()
    out = lab.call(["lean", "prove", "proofs/P.lean"])
    expect(lab.counts() == Counter(["M", "L", "P"]), str(lab.counts()))
    expect("definition audit ok: ./proofs/M.lean" in out and "axiom audit ok: proofs/P.lean" in out, out)
    outside = lab.put("Outside.lean", "theorem outside : True := True.intro\n", lab.area)
    lab.reset()
    lab.call(["lean", "prove", outside])
    expect(lab.counts() == Counter(["Outside", "RavenAudited"]), str(lab.counts()))


def o13(lab):
    lab.files(M=SPLIT)
    lab.put("Entry.lean", "import proofs.M\ntheorem entry : n = 1 := rfl\n")
    dest = lab.area / "oleans"
    direct = lab.area / "direct"
    direct.mkdir()
    lab.call(["--root=.", "-o", direct / "M.olean", "proofs/M.lean"], executable=lab.real)
    env = {"RAVEN_LEAN_OLEAN": str(dest)}
    lab.call(["lean", "olean", "proofs/M.lean"], extra=env)
    published = dest / "proofs"
    expect({p.name[1:] for p in published.iterdir()} == SUFFIXES, "missing split files")
    for suffix in SUFFIXES:
        expect((published / ("M" + suffix)).read_bytes() == (direct / ("M" + suffix)).read_bytes(), suffix)
    lab.call(["Entry.lean"], executable=lab.real, extra={"LEAN_PATH": str(dest)})
    lab.put("proofs/M.lean", GOOD["M"])
    lab.call(["lean", "olean", "proofs/M.lean"], extra=env)
    expect({p.name for p in published.iterdir()} == {"M.olean"}, "stale split files remain")
    lab.call(["Entry.lean"], executable=lab.real, extra={"LEAN_PATH": str(dest)})
    old = (published / "M.olean").read_bytes()
    (published / "M.ir").mkdir()
    lab.put("proofs/M.lean", SPLIT)
    lab.call(["lean", "olean", "proofs/M.lean"], code=1, extra=env)
    expect((published / "M.olean").read_bytes() == old, "olean replaced despite sidecar directory")


def order_fixture(lab):
    lab.files(R="theorem r : True := True.intro\n", S="theorem s : True := True.intro\n")
    lab.store.mkdir(parents=True)
    return lab.store / "times"


def run_order(lab):
    out = lab.verify(fresh=True, jobs=1)
    return re.findall(r"^ok +\w+ proofs/(\w).lean \(", out, re.M)


def d1(lab):
    times = order_fixture(lab)
    times.write_text(signed(HEADER + "90 proof proofs/P.lean\n10 proof proofs/L.lean\n1 definitions proofs/M.lean\n"
                                 "60 proof proofs/Q.lean\n50 proof proofs/R.lean\n50 proof proofs/S.lean\n"))
    actual = run_order(lab)
    expect(actual == list("MLPQRS"), f"expected MLPQRS, got {''.join(actual)}")


def d2(lab, damage):
    times = order_fixture(lab)
    body = HEADER + "90 proof proofs/P.lean\n"
    bad = {
        "missing": "", "sum": body + "sum " + "0" * 64 + "\n",
        "half": signed(body)[:40], "link": "", "zero": signed(body.replace("90", "0")),
        "dup": signed(body + "1 proof proofs/P.lean\n"), "header": signed(body.replace("times 1", "times 2")),
    }[damage]
    if damage == "link":
        target = lab.put("target", signed(body), lab.area)
        times.symlink_to(target)
    elif bad:
        times.write_text(bad)
    expect(run_order(lab) == list("RSMLPQ"), (lab.area / "calls.log").read_text())
    if damage == "link":
        expect(not times.is_symlink() and target.read_text() == signed(body), "history followed a symlink")


def d3(lab):
    lab.files()
    lab.verify()
    times = lab.store / "times"
    original = lab.call(["verify", "--list", "."])
    times.unlink()
    expect("0 ran, 4 reused" in lab.verify(), "missing estimates changed reuse")
    expect(not times.exists(), "all-reused run wrote estimates")
    high = signed(HEADER + "".join(f"86400000 {'definitions' if f == 'M' else 'proof'} proofs/{f}.lean\n" for f in sorted(NAMES)))
    times.write_text(high)
    expect("0 ran, 4 reused" in lab.verify() and times.read_text() == high, "estimates changed reuse")
    expect(lab.call(["verify", "--list", "."]) == original, "estimates changed the inventory")


def d4(lab):
    lab.files(P=GOOD["P"].replace("= 1", "= 2"))
    lab.verify(code=1)
    times = lab.store / "times"
    before = times.read_text()
    expect("proofs/P.lean" not in before and all(f"proofs/{f}.lean" in before for f in "MLQ"), before)
    lab.put("proofs/P.lean", GOOD["P"])
    lab.verify()
    after = times.read_text()
    expect(all(f"proofs/{f}.lean" in after for f in NAMES), after)


CASES = {fn.__name__.upper(): (fn, ()) for fn in
         (o1, o2, o4, o5, o6, o7, o10, o11, o12, o13, d1, d3, d4)}
CASES.update({f"O3-{file}-{fixture}": (o3, (file, fixture)) for file in ("M", "P") for fixture in BAD})
CASES["O10-shadow-defs"] = (o10_shadow, (False,))
CASES["O10-shadow-proof"] = (o10_shadow, (True,))
for number, case in (("O8", o8), ("O9", o9)):
    CASES.update({f"{number}-{damage}": (case, (damage,)) for damage in ("bit", "cut", "missing", "other")})
CASES.update({f"D2-{damage}": (d2, (damage,)) for damage in ("missing", "sum", "half", "zero", "dup", "header", "link")})


def run_case(area, name, binary):
    lab = Lab(area, name, binary)
    fn, args = CASES[name]
    fn(lab, *args)
    print(f"{name}: passed", flush=True)


MUTATIONS = {
    "N1": ([("cli/lean_verified.odin",
             "if !source_ok || !rule.same_digest(row.source, reuse.content_digest(string(source)))",
             "if !source_ok")], ["O6"]),
    "N2": ([("cli/lean_verified.odin",
             "if !read_ok || !rule.same_digest(row.olean, reuse.content_digest(string(data)))",
             "if !read_ok")], ["O9-other"]),
    "N3": ([("formal/discover_lean_order.odin", "{p.root = root; break}", "{break}"),
            ("formal/discover_lean_order.odin", "&& p.path == path && p.root == root", "&& p.path == path")], ["O4"]),
    "N4": ([("cli/lean.odin", 'value, audit_code := audit_artifact(directory, file, "axioms", ctx.olean_dir)',
             'if os.is_file(olean) {return 0}\n\t\t\tvalue, audit_code := audit_artifact(directory, file, "axioms", ctx.olean_dir)')], ["O3-P-axiom"]),
    "N5": ([("formal/schedule.odin", "if s.states[previous] < .Passed {continue outer}",
             "if false && s.states[previous] < .Passed {continue outer}")], ["O1"]),
    "N6": ([("formal/schedule.odin", "if s.order.chain == nil {return i, true}",
             "if i >= 0 {return i, true}")], ["D1"]),
    "N7": ([("cli/lean.odin", "if !path_lexists(src_split) {continue}",
             "if true || !path_lexists(src_split) {continue}")], ["O13", "O11"]),
}
ANCHORS = [Anchor(name, path, old) for name, (edits, _) in MUTATIONS.items() for path, old, _ in edits]


def rejected(area, name, binary):
    try:
        run_case(area, name, binary)
    except AssertionError as failure:
        print(f"{name}: rejected at {str(failure).splitlines()[0]}", flush=True)
        return str(failure)
    raise AssertionError(f"{name} unexpectedly passed")


def order_reject(tree, binary, name):
    argv = [binary, "quint", "test", ROOT / "specs/verify_order.qnt", "safe", "200", "30", "42"]
    env = dict(os.environ, RAVEN_RUNNER=str(tree / "tests/verify_order/replay"),
               RAVEN_BUILD_ROOT=str(tree / "builds"))
    result = subprocess.run(argv, cwd=tree, env=env, capture_output=True, text=True, timeout=TIMEOUT)
    output = result.stdout + result.stderr
    (tree / "replay.log").write_text(output)
    expect(result.returncode != 0 and "schedule_next chose" in output, f"{name}: unexpected replay verdict\n{output}")


def mutation(area, name):
    edits, cases = MUTATIONS[name]
    work = area / name
    work.mkdir()
    tree = work / "tree"
    for package in ("cli", "formal", "reuse", "support", "ir", "quint-odin", "lean-odin",
                    "tests/parity_native/spec", "tests/verify_order/replay"):
        shutil.copytree(ROOT / package, tree / package)
    for path, old, new in edits:
        source = tree / path
        text = source.read_text()
        expect(text.count(old) == 1, f"{name}: anchor changed")
        source.write_text(text.replace(old, new, 1))
    binary = tree / "raven"
    with (work / "build.log").open("w") as log:
        checked = subprocess.run(["odin", "check", "cli", "-vet"], cwd=tree, stdout=log,
                                 stderr=subprocess.STDOUT, timeout=TIMEOUT)
        expect(checked.returncode == 0, f"{name}: type check failed")
        built = subprocess.run(["odin", "build", "cli", "-o:none", f"-out:{binary}"], cwd=tree, stdout=log,
                               stderr=subprocess.STDOUT, timeout=TIMEOUT)
        expect(built.returncode == 0, f"{name}: build failed")
    for case in cases:
        failure = rejected(work, case, binary)
        reason = {
            ("N7", "O13"): "missing split files", ("N7", "O11"): "failed to open file",
            ("N1", "O6"): "held run exit 0", ("N2", "O9-other"): "held run exit 1",
            ("N3", "O4"): "expected exit 0, got 1",
            ("N4", "O3-P-axiom"): "expected exit 1, got 0",
            ("N5", "O1"): "expected one compile per file", ("N6", "D1"): "expected MLPQRS, got RSMLPQ",
        }[name, case]
        detail = failure
        if name in {"N3", "N7"}:
            detail += "\n" + "\n".join(p.read_text() for p in (work / case).rglob("log.txt"))
        if name == "N3":
            expect("environment already contains" in detail, f"{name}: no module collision\n{detail}")
        expect(reason in detail, f"{name}: unexpected failure: {detail}")
    if name in {"N5", "N6"}:
        order_reject(tree, binary, name)
    print(f"{name}: mutant rejected", flush=True)


def main(argv):
    scratch = Scratch(ROOT / ".raven", "lean-once.")
    area = Path(scratch.path)
    print(f"Lean once logs in {area}", flush=True)
    start = time.monotonic()
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    status = 1
    try:
        if argv[:1] == ["--base"]:
            path = Path(argv[1]).resolve()
            for name, reason in (("O1", "expected one compile"), ("O7", "ran, 3 reused"), ("O13", "missing split files")):
                expect(reason in rejected(area, name, path), f"unexpected base failure for {name}")
        else:
            shim_for(area, Path(real_tool("lean")).resolve())
            controls_only = argv == ["--controls"]
            names = sorted({case for _, cases in MUTATIONS.values() for case in cases}) if controls_only else argv or list(CASES)
            failures = []
            with ThreadPoolExecutor(max_workers=3) as workers:
                pending = {name: workers.submit(run_case, area, name, BIN) for name in names}
                for name, task in pending.items():
                    try:
                        task.result()
                    except Exception as err:
                        failures.append(f"{name}: {err}")
            expect(not failures, "\n".join(failures))
            if not argv or controls_only:
                def controls_run():
                    with ThreadPoolExecutor(max_workers=3) as workers:
                        list(workers.map(lambda name: mutation(area, name), MUTATIONS))
                gate("test:verify-reuse", len(names), ANCHORS, controls_run, root=ROOT)
        status = 0
    except Exception as err:
        print(str(err), file=sys.stderr)
    finally:
        elapsed = time.monotonic() - start
        after = resource.getrusage(resource.RUSAGE_CHILDREN)
        cpu = after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime
        print(f"Lean once exit {status}, wall {elapsed:.1f}s, child CPU {cpu:.1f}s, load {os.getloadavg()[0]:.1f}")
        return scratch.finish(status)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
