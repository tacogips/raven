"""Exercise the combination limit, the timing safety net and model authoring template."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

from project_verify import Lab, ROOT, RAVEN, files, model
from verify_reuse import command, mutation_tree, native_build, real_tool, replace
from fault_controls import Anchor, gate

FIXTURES = ROOT / "tests/fixtures/slow_models"
LABEL = "model specs/model.qnt"
RETRY = "QUINT_RETRY_NONDET_SMALLER_THAN"
SLOW = (FIXTURES / "slow.qnt").read_text().replace("module slow", "module model")
IDLE = (ROOT / "docs/templates/bounded_model.qnt").read_text().replace("module bounded_model", "module model")
PROOF = "combination limit exceeded for " + LABEL
RATE = "warning " + LABEL + ":"
STOP = "stopped " + LABEL + ":"
TIMEOUT = 1800
FAKE = r'''
import json, os, resource, signal, subprocess, sys, time
from pathlib import Path
argv = sys.argv[1:]
if argv == ["--version"]:
    print("0.35.1")
    sys.exit(0)
with RECORDS.open("a") as log:
    log.write(json.dumps({"argv": argv, "retry": os.environ.get(RETRY)}) + "\n")
if REAL and (MODE == "real" or argv[:1] == ["typecheck"]):
    os.execv(REAL, [REAL, *argv])
if argv[:2] != ["run", "specs/model.qnt"]:
    sys.exit(0)
if MODE == "sleep":
    child = subprocess.Popen([sys.executable, "-I", "-c",
        "import signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); time.sleep(24)"],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    PID_FILE.write_text(f"{os.getpid()} {child.pid}")
    time.sleep(16)
    sys.exit(0)
if MODE in ("cpu", "group"):
    soft, _ = resource.getrlimit(resource.RLIMIT_CPU)
    print(f"processor limit inherited by simulator: {soft}", flush=True)
    if 0 < soft <= (3 if MODE == "cpu" else 1):
        signal.raise_signal(signal.SIGXCPU)
    sys.exit(0)
if MODE == "rate":
    until = time.process_time() + RATE_SECONDS
    while time.process_time() < until:
        pass
    print(f"[ok] No violation found ({int(RATE_SECONDS * 1000)}ms at 6 traces/second).")
else:
    print("[ok] No violation found (60000ms at 1 traces/second).")
'''


class Mismatch(AssertionError):
    pass


def expect(condition, result, detail):
    if not condition:
        raise Mismatch(f"{detail}\nexit {result.returncode}\n{result.stdout}{result.stderr}")


class Case:
    def __init__(self, directory, binary, mode="", source=None, retry=None, rate_seconds=0.15):
        directory.mkdir(parents=True)
        self.directory = directory
        self.lab = Lab(directory, binary)
        self.project = self.lab.project("model")
        self.lab.env["RAVEN_VERIFY_FRESH"] = "0"
        self.lab.env["RAVEN_KEEP_TEST_SCRATCH"] = "1"
        self.lab.env.pop(RETRY, None)
        if retry is not None:
            self.lab.env[RETRY] = retry
        self.records = directory / "quint.jsonl"
        self.pids = directory / "pids"
        tool = self.lab.fakes / "quint"
        variables = (f"from pathlib import Path\n"
                     f"RECORDS = Path({str(self.records)!r})\n"
                     f"PID_FILE = Path({str(self.pids)!r})\n"
                     f"REAL = {self.lab.tools['quint'] if mode in ('real', 'cpu') else ''!r}\n"
                     f"RETRY = {RETRY!r}\nMODE = {mode!r}\nRATE_SECONDS = {rate_seconds!r}\n")
        tool.write_text(f"#!{self.lab.tools['python']} -I\n" + variables + FAKE)
        files(self.project, {"specs/model.qnt": source if source is not None else model("model")})
        self.config()

    def config(self, time_budget=None, configs=None):
        config = {"version": 1, "models": {"specs/model.qnt": configs if configs is not None else {
            "samples": 100, "steps": 60,
        }}}
        if time_budget is not None:
            config["time"] = time_budget
        files(self.project, {"raven.json": json.dumps(config)})

    def environment(self):
        return self.lab.fake_env(self.project)

    def args(self, *args):
        return [self.lab.raven, "verify", "--jobs", "2", *args]

    def run(self, *args):
        self.records.unlink(missing_ok=True)
        return command(self.args(*args), self.project, self.environment(), self.directory, None)

    def starts(self):
        if not self.records.exists():
            return []
        return [json.loads(row) for row in self.records.read_text().splitlines()]

    def full_runs(self):
        return [row for row in self.starts() if row["argv"][:2] == ["run", "specs/model.qnt"]
                and "--no-invariant" not in row["argv"]]

    def process_ids(self):
        if self.pids.exists():
            ids = tuple(map(int, self.pids.read_text().split()))
            if len(ids) == 2:
                return ids
        return ()


def await_condition(check, seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        value = check()
        if value:
            return value
        time.sleep(0.02)
    return check()


def exists(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def kill_remaining(case):
    ids = case.process_ids()
    for pid in reversed(ids):
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    if ids and not await_condition(lambda: not any(map(exists, ids)), 5):
        raise AssertionError(f"fixture did not reap {ids}")


def s1(directory, binary):
    case = Case(directory, binary, "real", SLOW)
    case.config(configs={"samples": 20, "steps": 60})
    result = case.run()
    expect(result.returncode == 1 and result.stdout.count(PROOF) == 2 and
           result.stdout.index(PROOF) < result.stdout.index("FAIL") and
           result.stdout.index(PROOF, result.stdout.index("FAIL")) > result.stdout.index("1 failed") and
           all(s in result.stdout for s in ("20736", "12 x 12 x 12 x 12", "after 2 of 60 steps",
                                           "idle step", "inside the action")) and
           not case.full_runs() and RATE not in result.stdout, result, "S1 confirmed combination limit")


def s2(directory, binary):
    running = SLOW.replace("count < 2", "count < 100 + a + b + c + d").replace("count <= 2", "count <= 100")
    for name, source in (("template", IDLE), ("repaired", (FIXTURES / "repaired.qnt").read_text()),
                         ("full-probe", running)):
        case = Case(directory / name, binary, "real", source)
        case.config(configs={"samples": 20, "steps": 3})
        result = case.run()
        expect(result.returncode == 0 and not any(line.startswith(("warning ", "note ", "stopped ", PROOF))
               for line in result.stdout.splitlines()), result, "S2 completed model")
        if name == "full-probe":
            expect(any("--no-invariant" in row["argv"] for row in case.starts()), result, "S2 bounded probe ran")
    template = ROOT / "docs/templates/bounded_model.qnt"
    command([real_tool("quint"), "test", template, "--match", "^terminal$", "--backend", "rust",
             "--seed", "42"], ROOT, os.environ, directory)


def s3(directory, binary):
    source = SLOW.replace("oneOf(1.to(12))", "oneOf(1.to(20 - count))")
    case = Case(directory, binary, "cpu", source)
    case.config({"limit": 1}, configs={"samples": 60, "steps": 60})
    result = case.run()
    expect(result.returncode == 1 and STOP in result.stdout and "limit of 3 s of processor time" in result.stdout and
           "choice product is unknown" in result.stdout and "1 ran, 0 reused" in result.stdout,
           result, "S3 processor limit on unknown product")


def s4(directory, binary):
    case = Case(directory, binary, "real", IDLE)
    result = case.run()
    expect(result.returncode == 0 and len(case.full_runs()) == 1, result, "S4 first pass")
    for budget in (None, {"parts": {LABEL: {"rate": 0, "stop": 1200, "reason": "Reuse fixture."}}}):
        case.config(budget)
        result = case.run()
        expect(result.returncode == 0 and "0 ran, 1 reused" in result.stdout and not case.starts(),
               result, "S4 changed safety net keeps stored pass")


def s5(directory, binary, live=False):
    case = Case(directory, binary, "rate", rate_seconds=10.5 if live else 0.15)
    case.config(configs={"samples": 100 if live else 1, "steps": 60})
    result = case.run()
    expect(result.returncode == 0 and result.stdout.count(RATE) == 2 and "below 20" in result.stdout,
           result, "S5 rate named twice")
    repeat = case.run()
    expect(repeat.returncode == 0 and RATE not in repeat.stdout and "0 ran, 1 reused" in repeat.stdout and
           not case.full_runs(), repeat, "S5 rate warning preserves reuse")


def s6(directory, binary):
    case = Case(directory, binary, "instant")
    result = case.run()
    expect(result.returncode == 0 and RATE not in result.stdout, result, "S6 short CPU time")


def rate_override(directory, binary, rate):
    case = Case(directory, binary, "rate")
    case.config({"parts": {LABEL: {"rate": rate, "reason": "Rate fixture."}}}, configs={"samples": 1})
    result = case.run()
    expect(result.returncode == 0 and RATE not in result.stdout, result, f"S7 rate override {rate}")


def s8(directory, binary):
    case = Case(directory, binary, "sleep")
    case.config({"limit": 1})
    try:
        result = case.run()
        ids = case.process_ids()
        expect(ids and result.returncode == 1 and STOP in result.stdout and "limit of 12 s of elapsed time" in result.stdout,
               result, "S8 elapsed time limit")
        expect(await_condition(lambda: not any(map(exists, ids)), 5), result, "S8 group still alive")
    finally:
        kill_remaining(case)


def s9(directory, binary):
    case = Case(directory, binary, "sleep")
    case.config({"limit": 1})
    process = subprocess.Popen(case.args(), cwd=case.project, env=case.environment(), text=True,
                               stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        ids = await_condition(case.process_ids, 10)
        if not ids:
            raise AssertionError("S9 Quint did not start")
        process.send_signal(signal.SIGTERM)
        out, err = process.communicate(timeout=TIMEOUT)
        result = subprocess.CompletedProcess(process.args, process.returncode, out, err)
        (directory / "terminated.log").write_text(f"exit {result.returncode}\n{out}{err}")
        expect(result.returncode == -signal.SIGTERM and await_condition(lambda: not any(map(exists, ids)), 5),
               result, "S9 Raven and its group end on TERM")
    finally:
        if process.poll() is None:
            process.kill()
        process.communicate(timeout=TIMEOUT)
        kill_remaining(case)


def s10(directory, binary):
    case = Case(directory, binary, "group", model("model", "  val safe2 = true\n"))
    case.config({"limit": 1, "parts": {LABEL: {"stop": 1, "reason": "Grouped limit fixture."}}},
                configs=[{"invariant": "safe"}, {"invariant": "safe2"}])
    result = case.run()
    expect(result.returncode == 1 and len(case.full_runs()) == 1 and "--invariants" in case.full_runs()[0]["argv"] and
           result.stdout.count(STOP) == 1 and "2 failed" in result.stdout, result, "S10 common limit failed both members")


def s11(directory, binary):
    case = Case(directory, binary)
    for label, entry, marker in (
        (LABEL, {"stop": 300}, "reason"), (LABEL, {"rate": 5}, "reason"),
        (LABEL, {"stop": 300, "reason": " "}, "reason"),
        (LABEL, {"stop": 1, "reason": "too short"}, "stop"),
        (LABEL, {"rate": 20, "reason": "range"}, "rate"), (LABEL, {"rate": -1, "reason": "range"}, "rate"),
        ("proof proofs/a.lean", {"stop": 300, "reason": "wrong kind"}, "stop"),
        ("proof proofs/a.lean", {"rate": 5, "reason": "wrong kind"}, "rate"),
        (LABEL, {"reason": "alone"}, "limit, stop, rate or combinations"),
        (LABEL, {"combinations": 1}, "reason"),
        (LABEL, {"combinations": 0, "reason": "zero"}, "positive integer"),
        ("proof proofs/a.lean", {"combinations": 1, "reason": "wrong kind"}, "combinations"),
    ):
        case.config({"parts": {label: entry}})
        result = case.run("--list")
        expect(result.returncode == 2 and f"time.parts.{label}" in result.stderr and marker in result.stderr and
               not case.starts(), result, "S11 invalid policy")


def s12(directory, binary):
    for value in (None, "7"):
        case = Case(directory / str(value), binary, "instant", retry=value)
        result = case.run()
        starts = case.starts()
        expect(result.returncode == 0 and bool(starts) and all(row["retry"] == value for row in starts),
               result, "S12 unchanged retry environment")
    case = Case(directory / "cutoff", binary, "real", SLOW, retry="7")
    result = case.run()
    expect(result.returncode == 0 and PROOF not in result.stdout and len(case.full_runs()) == 1,
           result, "S12 cutoff prevents a false combination report")


def s13(directory, binary):
    for fixture, fails in (("slow_guard", True), ("repaired_guard", False)):
        case = Case(directory / fixture, binary, "real", (FIXTURES / f"{fixture}.qnt").read_text())
        case.config(configs={"samples": 4, "steps": 3})
        result = case.run()
        if fails:
            expect(result.returncode == 1 and result.stdout.count(PROOF) == 2 and
                   all(text in result.stdout for text in ("advance, branch/conjunct 1", "1331 combinations",
                                                          "(11 x 11 x 11)", "above 1000",
                                                          "move the guard before those choices")) and
                   not any(row["argv"][:2] == ["run", "specs/model.qnt"] for row in case.starts()),
                   result, "S13 rejects the independent choices before any simulation")
        else:
            expect(result.returncode == 0 and not any(line.startswith(("warning ", "note ", "stopped ", PROOF))
                   for line in result.stdout.splitlines()) and len(case.full_runs()) == 1,
                   result, "S13 accepts guards before unrelated choices")


def s14(directory, binary):
    source = (FIXTURES / "slow_guard.qnt").read_text()
    case = Case(directory, binary, "real", source)
    simulation = {"samples": 4, "steps": 3}
    case.config({"combinations": 1331}, configs=simulation)
    result = case.run()
    expect(result.returncode == 0 and len(case.full_runs()) == 1, result, "S14 accepts an exact limit")
    case.config({"combinations": 999, "parts": {LABEL: {"combinations": 1331, "reason": "Bounded model."}}},
                configs=simulation)
    result = case.run()
    expect(result.returncode == 0 and "1 reused" in result.stdout and not case.starts(),
           result, "S14 same effective limit reuses")
    case.config({"combinations": 1330}, configs=simulation)
    result = case.run()
    expect(result.returncode == 1 and PROOF in result.stdout and "above 1330" in result.stdout
           and not case.full_runs(), result, "S14 stricter limit rejects a previously passing model")
    case.config({"combinations": 10**30}, configs=simulation)
    result = case.run()
    expect(result.returncode == 0 and len(case.full_runs()) == 1, result, "S14 accepts a large positive limit")


def s15(directory, binary):
    source = (FIXTURES / "slow_guard.qnt").read_text().replace(
        '  val safe =', '  val safe2 = count <= 2\n  val safe =')
    case = Case(directory, binary, "real", source)
    configs = [{"invariant": "safe", "samples": 4, "steps": 3},
               {"main": "model", "invariant": "safe2", "samples": 4, "steps": 3}]
    case.config({"parts": {LABEL: {"combinations": 1331, "reason": "Both invariants."}}}, configs=configs)
    result = case.run()
    expect(result.returncode == 0 and len(case.full_runs()) == 1 and "--invariants" in case.full_runs()[0]["argv"],
           result, "S15 shares equal combination limits")
    # Use the full canonical label from the failed part instead of guessing its ordering.
    case.config(configs=configs)
    failed = case.run("--fresh")
    expect(failed.returncode == 1 and "2 failed" in failed.stdout and not case.full_runs(),
           failed, "S15 shared failure propagates to both models")
    failed_labels = [line.removeprefix("failed ").split(": exit", 1)[0] for line in failed.stdout.splitlines()
                     if line.startswith("failed " + LABEL)]
    expect(len(set(failed_labels)) == 2, failed, "S15 has two separately labelled configurations")
    case.config({"parts": {failed_labels[0]: {"combinations": 1331, "reason": "Only this invariant."}}},
                configs=configs)
    result = case.run("--fresh")
    expect(result.returncode == 1 and "1 passed, 1 failed" in result.stdout and
           len(case.full_runs()) == 1 and "--invariant" in case.full_runs()[0]["argv"],
           result, "S15 runs configurations with different combination limits independently")


CONTROLS = (
    ("formal/choices.odin", "if taken == steps {return .Runs_On, taken}", "if taken == steps {return .Ended, taken}", "s2"),
    ("cli/process_limit_posix.odin", "if leader_alive {posix.kill(pid, .SIGKILL)}\n\tposix.kill(-pid, .SIGKILL)",
     "if leader_alive {posix.kill(pid, .SIGKILL)}", "s8"),
    ("formal/budget.odin", "measured_ms := min(wall_ms, cpu_ms)\n\tif measured_ms < RATE_MEASURED_MS",
     "_ = cpu_ms\n\tmeasured_ms := wall_ms\n\tif measured_ms < RATE_MEASURED_MS", "s6"),
    ("cli/verify_run_posix.odin", 'found && r.decided.stopped[group] != ""',
     'found && false', "s10"),
    ("cli/verify_run_posix.odin", "r.budget.enforced && verdict == .Slow, r.dirs[p.part]",
     "(r.budget.enforced && verdict == .Slow) || len(p.notes) > 0, r.dirs[p.part]", "s5"),
    ("cli/verify_run_posix.odin", "if p.choices.guard.product > p.limits.combinations {\n\t\t\t\t\treturn true",
     "if false {\n\t\t\t\t\treturn true", "s13"),
)


def build_rate_fixture(directory, package):
    odin = real_tool("odin")
    flag = "-define:RAVEN_TEST_RATE_MEASURED_MS=100"
    binary = directory / "raven-rate-fixture"
    command([odin, "check", package, "-vet", flag], ROOT, None, directory)
    command([odin, "build", package, "-vet", flag, "-o:none", f"-out:{binary}"], ROOT, None, directory)
    return binary


def main():
    directory = Path(tempfile.mkdtemp(prefix="slow-models.", dir=ROOT / ".raven")).resolve()
    print("slow-model evidence:", directory, flush=True)
    cases = {f"s{n}": globals()[f"s{n}"] for n in range(1, 16) if n != 7}
    cases["s7-lower"] = lambda where, binary: rate_override(where, binary, 5)
    cases["s7-zero"] = lambda where, binary: rate_override(where, binary, 0)

    def run_case(name, binary=RAVEN, expected_failure=False):
        try:
            cases[name](directory / name, binary)
        except Mismatch as err:
            if not expected_failure:
                raise
            print(f"{name} rejected the base\n{err}", flush=True)
        else:
            if expected_failure:
                raise AssertionError(f"{name} passed on the base")
            print(f"{name} passed", flush=True)

    baseline = sys.argv[1:] and sys.argv[1] == "--base"
    chosen = (sys.argv[3:] or ("s1", "s3", "s5", "s8")) if baseline else tuple(cases)
    binary = Path(sys.argv[2]).resolve() if baseline else RAVEN
    if baseline:
        chosen_binary = lambda name: binary
        cases["s5"] = lambda where, raven: s5(where, raven, live=True)
    else:
        rate_binary = build_rate_fixture(directory, ROOT / "cli")
        chosen_binary = lambda name: rate_binary if name in ("s5", "s7-lower", "s7-zero") else binary
    with ThreadPoolExecutor(max_workers=3) as pool:
        list(pool.map(lambda name: run_case(name, chosen_binary(name), baseline), chosen))
    if baseline:
        return

    def mutants():
        def one(item):
            i, (path, old, new, name) = item
            home = directory / f"K{i}"
            home.mkdir()
            tree = mutation_tree(home, "source", ("cli", "ir", "support", "formal", "reuse",
                                                 "quint-odin", "lean-odin", "tests/parity_native/spec"))
            replace(tree / path, old, new)
            if name == "s5":
                binary = build_rate_fixture(home, tree / "cli")
            else:
                binary = native_build(home, real_tool("odin"), tree / "cli", "raven")
            try:
                cases[name](home / name, binary)
            except Mismatch as err:
                print(f"K{i} rejected\n{err}", flush=True)
            else:
                raise AssertionError(f"K{i} survived")
        with ThreadPoolExecutor(max_workers=3) as pool:
            list(pool.map(one, enumerate(CONTROLS, 1)))

    anchors = [Anchor(f"K{i}", path, old) for i, (path, old, _, _) in enumerate(CONTROLS, 1)]
    gate("test:slow-models", len(chosen), anchors, mutants, root=ROOT)


if __name__ == "__main__":
    main()
