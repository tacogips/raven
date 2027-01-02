"""Check bounded source schedules using the native compiler and formal backends."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
from string import Template
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from check_modes import controls

FIXTURES = ROOT / "tests/ir_concurrency"
RUN = ROOT / ".raven/ir-concurrency"
RAVEN = ROOT / "bin/raven"
IR = ROOT / "bin/raven-ir"
LEAN = ROOT / "bin/raven-lean"
TIMEOUT = 1800
FIELDS = "x a l0 l1 m0 m1 ok0 ok1 pc0 pc1 seen01 seen10".split()
BOOL_FIELDS = {"ok0", "ok1", "seen01", "seen10"}
ZERO = tuple(False if key in BOOL_FIELDS else 0 for key in FIELDS)
GOOD = (False, False, False, False, True)
COMPLETED = (True, False, False, False, True)
INVALID = (False, False, False, False, False)
ATTR = "-custom-attribute:raven_checked,raven_wrap,raven_thread"
WORKERS = {
    "counter": ("lock0 read write_add unlock0",) * 2,
    "order": ("lock0 lock1 unlock1 unlock0",) * 2,
    "atomic": ("atomic_store atomic_add atomic_load", "atomic_compare_exchange"),
    "racy": ("idle read write_add idle", "lock0 read write_add unlock0"),
    "inverted": ("lock0 lock1 unlock1 unlock0", "lock1 lock0 unlock0 unlock1"),
}
PROPERTIES = {
    "counter": ("safe",),
    "order": ("safe",),
    "racy": ("noRace", "correctTotal"),
    "inverted": ("noDeadlock", "noInversion"),
}


def run(work, name, args, expect=0, *, env=None, cwd=ROOT):
    args = [str(x) for x in args]
    log = work / f"{name}.log"
    start = time.monotonic()
    with log.open("w") as stream:
        print(f"argv={json.dumps(args)}", file=stream, flush=True)
        try:
            process = subprocess.run(args, cwd=cwd, env=env, stdout=stream,
                                     stderr=subprocess.STDOUT, timeout=TIMEOUT)
        except subprocess.TimeoutExpired:
            print(f"timeout after {TIMEOUT}s", file=stream)
            raise
        elapsed = time.monotonic() - start
        print(f"exit={process.returncode} elapsed={elapsed:.3f}s", file=stream)
    contents = log.read_text()
    if process.returncode != expect:
        raise AssertionError(f"{name} expected exit {expect}, got {process.returncode}: {log}\n{contents}")
    return "\n".join(contents.splitlines()[1:-1])


def altered(case, source):
    if case == "racy":
        changes = {
            "t0_0_lock0 :: proc(s: ^State) { s.m0 = 1 }": "t0_0_idle :: proc(s: ^State) {}",
            "t0_3_unlock0 :: proc(s: ^State) { s.m0 = 0 }": "t0_3_idle :: proc(s: ^State) {}",
        }
    elif case == "inverted":
        changes = {
            "t1_0_lock0 :: proc(s: ^State) { s.m0 = 2 }": "t1_0_lock1 :: proc(s: ^State) { s.m1 = 2 }",
            "t1_1_lock1 :: proc(s: ^State) { s.m1 = 2 }": "t1_1_lock0 :: proc(s: ^State) { s.m0 = 2 }",
            "t1_2_unlock1 :: proc(s: ^State) { s.m1 = 0 }": "t1_2_unlock0 :: proc(s: ^State) { s.m0 = 0 }",
            "t1_3_unlock0 :: proc(s: ^State) { s.m0 = 0 }": "t1_3_unlock1 :: proc(s: ^State) { s.m1 = 0 }",
        }
    else:
        raise AssertionError(case)
    for before, after in changes.items():
        assert source.count(before) == 1 and after not in source, (case, before)
        source = source.replace(before, after, 1)
    return source


def extract(work, case, source, baseline=None):
    src = work / "src"
    src.mkdir(parents=True)
    (src / "workers.odin").write_text(source)
    operands = ["--fragment=advanced", src]
    out = run(work, "ir-check", [IR, "check", *operands])
    assert "ok " in out, out
    obligations = run(work, "obligations", [IR, "obligations", *operands])
    ordinary = json.loads(run(work, "dump", [IR, "dump", *operands]))
    steps = ordinary["schedule"]
    want = [(tid, pc, f"t{tid}_{pc}_{op}") for tid, ops in enumerate(WORKERS[case])
            for pc, op in enumerate(ops.split())]
    assert [(entry["tid"], entry["pc"], entry["proc"]) for entry in steps] == want, steps
    assert obligations.count("Mutex_Free") == sum("_lock" in name for _, _, name in want)
    assert obligations.count("Mutex_Owned") == sum("_unlock" in name for _, _, name in want)
    for language, filename, module in (("quint", "workers.qnt", "workers"), ("lean", "Workers.lean", "Workers")):
        options = [*operands, "--module", module]
        if baseline:
            # The command must report stale output, and never overwrite it.
            previous = (baseline / filename).read_bytes()
            out = run(work, f"stale-{language}", [IR, f"check-{language}", *options, baseline / filename], 1)
            assert re.search(r"stale|mismatch|differs", out, re.I), out
            assert previous == (baseline / filename).read_bytes()
        run(work, f"extract-{language}", [IR, f"extract-{language}", *options, "-o", work / filename])
        run(work, f"fresh-{language}", [IR, f"check-{language}", *options, work / filename])


def compile_native(work, case):
    workers = [row.split() for row in WORKERS[case]]
    table = []
    for tid, operations in enumerate(workers):
        row = []
        for pc, op in enumerate(operations):
            operation = "Lock" if op.startswith("lock") else "Unlock" if op.startswith("unlock") else "Plain"
            mutex = int(op[-1]) if operation != "Plain" else 0
            row.append(f"{{workers.t{tid}_{pc}_{op}, .{operation}, {mutex}}}")
        row += ["{}"] * (8 - len(row))
        table.append("{" + ", ".join(row) + "}")
    runner = work / "driver"
    runner.mkdir()
    source = Template((FIXTURES / "native.odin.txt").read_text()).substitute(
        INSTRUCTIONS="[2][8]Instruction{" + ", ".join(table) + "}",
        COUNTS="[2]u8{" + ", ".join(str(len(ops)) for ops in workers) + "}",
    )
    (runner / "main.odin").write_text(source)
    opts = [f"-collection:repo={ROOT}", ATTR, "-vet"]
    run(work, "native-check", ["odin", "check", runner, *opts])
    run(work, "native-build", ["odin", "build", runner, *opts, "-o:none", f"-out:{work / 'native'}"])


def atom(value):
    return str(value).lower()


def native(work, name, initial, requests):
    args = [str(int(v)) for v in initial] + [str(v) for request in requests for v in request]
    output = run(work, name, [work / "native", work / "src", *args])
    rows = []
    for line in output.splitlines():
        status, *fields = line.split()
        values = tuple({"true": True, "false": False}[v] if v in ("true", "false") else int(v) for v in fields)
        assert len(values) == 17, line
        rows.append((status, values[:12], values[12:]))
    assert len(rows) == 1 + len(requests), output
    return rows


def state(**fields):
    return tuple(fields.get(key, default) for key, default in zip(FIELDS, ZERO))


def vector(tid, pc, status="Advanced", flags=GOOD, **fields):
    return (tid, pc), (status, state(**fields), flags)


VECTORS = {
    "counter": [
        ("guards", ZERO, [
            vector(2, 0, "Invalid"),
            vector(0, 1, "Invalid"),
            vector(0, 0, m0=1, pc0=1),
            vector(1, 0, "Blocked", m0=1, pc0=1),
            vector(0, 1, m0=1, pc0=2),
            vector(0, 2, m0=1, pc0=3, x=1),
            vector(0, 3, pc0=4, x=1),
            vector(0, 4, "Done", pc0=4, x=1),
        ]),
        ("double", state(m0=1), [vector(0, 0, "Double_Lock", m0=1)]),
        ("unowned", state(pc0=3, m0=2), [vector(0, 3, "Unowned", pc0=3, m0=2)]),
        ("bad-owner", state(m0=3), [vector(0, 0, "Invalid", INVALID, m0=3)]),
        ("bad-pc", state(pc1=5), [vector(1, 5, "Invalid", INVALID, pc1=5)]),
    ],
    "order": [
        ("nest", ZERO, [
            vector(0, 0, m0=1, pc0=1),
            vector(0, 1, m0=1, m1=1, pc0=2, seen01=True),
            vector(0, 2, m0=1, pc0=3, seen01=True),
            vector(0, 3, pc0=4, seen01=True),
            vector(1, 0, m0=2, pc0=4, pc1=1, seen01=True),
            vector(1, 1, m0=2, m1=2, pc0=4, pc1=2, seen01=True),
        ]),
    ],
    "atomic": [
        ("success", ZERO, [
            vector(0, 0, a=255, pc0=1),
            vector(0, 1, a=1, l0=255, pc0=2),
            vector(1, 0, a=7, l0=255, l1=1, ok1=True, pc0=2, pc1=1),
            vector(0, 2, flags=COMPLETED, a=7, l0=7, l1=1, ok1=True, pc0=3, pc1=1),
        ]),
        ("failure", ZERO, [
            vector(0, 0, a=255, pc0=1),
            vector(1, 0, a=255, l1=255, pc0=1, pc1=1),
            vector(0, 1, a=1, l0=255, l1=255, pc0=2, pc1=1),
            vector(0, 2, flags=COMPLETED, a=1, l0=1, l1=255, pc0=3, pc1=1),
        ]),
    ],
    "racy": [
        ("lost-update", ZERO, [
            vector(0, 0, pc0=1),
            vector(1, 0, m0=2, pc0=1, pc1=1),
            vector(0, 1, flags=(False, False, True, False, True), m0=2, pc0=2, pc1=1),
            vector(1, 1, flags=(False, False, True, False, True), m0=2, pc0=2, pc1=2),
            vector(0, 2, x=1, m0=2, pc0=3, pc1=2),
            vector(1, 2, x=1, m0=2, pc0=3, pc1=3),
            vector(0, 3, x=1, m0=2, pc0=4, pc1=3),
            vector(1, 3, flags=COMPLETED, x=1, pc0=4, pc1=4),
        ]),
    ],
    "inverted": [
        ("deadlock", ZERO, [
            vector(0, 0, m0=1, pc0=1),
            vector(1, 0, flags=(False, True, False, False, True), m0=1, m1=2, pc0=1, pc1=1),
            vector(0, 1, "Blocked", (False, True, False, False, True), m0=1, m1=2, pc0=1, pc1=1),
            vector(1, 1, "Blocked", (False, True, False, False, True), m0=1, m1=2, pc0=1, pc1=1),
        ]),
    ],
}


def model_state(values, language):
    if language == "lean":
        return "⟨⟨" + ", ".join(map(atom, values[:8])) + "⟩, " + ", ".join(map(atom, values[8:])) + "⟩"
    members = [f"{k}: {atom(v)}" for k, v in zip(FIELDS, values)]
    return "{ st: { " + ", ".join(members[:8]) + " }, " + ", ".join(members[8:]) + " }"


def compare_vectors(work, case, lean_env):
    lean = ["import Workers", "open Workers"]
    quint = ['module vectors {', '  import workers.* from "./workers"', '  val matchRows = all {']
    index = 0
    for name, initial, rows in VECTORS[case]:
        got = native(work, f"native-{name}", initial, [request for request, _ in rows])
        assert got[1:] == [expected for _, expected in rows], (name, got, rows)
        before = initial
        for (tid, pc), (status, after, flags) in rows:
            ls, la = model_state(before, "lean"), model_state(after, "lean")
            index += 1
            lean.append(f"theorem fixedRow{index} : (match advance {ls} {tid} {pc} with")
            lean.append(f"  | .ok (next, status) => decide (next = {la} ∧ status = .{status})")
            lean.append("  | .error _ => false) = true := by decide")
            qs, qa = model_state(before, "quint"), model_state(after, "quint")
            quint.append(f'    advance({qs}, {tid}, {pc}) == {{ next: {qa}, status: "{status}" }},')
            for predicate, expected in zip(("complete", "deadlock", "race", "inversion"), flags):
                quint.append(f"    {predicate}({qa}) == {atom(expected)},")
                lean.append(f"#guard {predicate} {la} == {atom(expected)}")
            before = after
    quint += ['  }', '  run fixedRowsTest = assert(matchRows)', '}']
    (work / "vectors.qnt").write_text("\n".join(quint) + "\n")
    (work / "Vectors.lean").write_text("\n".join(lean) + "\n")
    run(work, "quint-vectors", ["quint", "test", work / "vectors.qnt", "--main", "vectors",
                               "--backend", "rust", "--max-samples", "1"])
    run(work, "lean-vectors", [LEAN, "prove", work / "Vectors.lean"], env=lean_env)


def prove(work, original, mutant=False):
    name = f"{original.capitalize()}Proofs.lean"
    proof = work / name
    proof.write_bytes((FIXTURES / name).read_bytes())
    env = {**os.environ, "RAVEN_LEAN_SRC": str(work), "RAVEN_LEAN_OLEAN": str(work / "olean")}
    output = run(work, "proof", [LEAN, "prove", proof], int(mutant), env=env)
    assert "definition audit ok:" in output, output
    if mutant:
        theorem = {"counter": "firstOwner", "order": "secondOrder"}[original]
        diagnostics = re.findall(rf"{name}:(\d+):\d+: error: (.+)", output)
        lines = proof.read_text().splitlines()
        start = next(i for i, l in enumerate(lines, 1) if l.startswith(f"theorem {theorem} "))
        end = next((i for i, l in enumerate(lines, 1) if i > start and l.startswith("theorem ")), len(lines)+1)
        assert len(re.findall(r"(?m)^.*: error:", output)) == len(diagnostics) > 0, output
        assert len({line for line, _ in diagnostics}) == 1, output
        assert all(start < int(line) < end and ("rfl" in reason or "unsolved goals" in reason)
                   for line, reason in diagnostics), output
    else:
        assert "axiom audit ok:" in output, output
    return env


def itf_value(value):
    return int(value["#bigint"]) if isinstance(value, dict) else value


def replay_itf(work, invariant, trace, *, witness=True, label=None):
    states = json.loads(trace.read_text())["states"]
    assert states[0]["op"] == "init"
    assert all(not s["faulted"] for s in states)
    requests = [(itf_value(s["tid"]), itf_value(s["pc"])) for s in states[1:] if s["op"] == "step"]
    rows = iter(native(work, f"replay-{label or invariant}", ZERO, requests))
    status, value, flags = next(rows)
    for i, row in enumerate(states):
        if row["op"] == "step":
            status, value, flags = next(rows)
            if witness:
                assert status == "Advanced", (row, status)
        elif row["op"] == "idle":
            assert itf_value(row["tid"]) == itf_value(row["pc"]) == -1
            assert flags[0] or flags[1], row
        else:
            assert i == 0, row
        vals = {**row["current"], **row["current"]["st"]}
        expected = tuple(itf_value(vals[k]) for k in FIELDS)
        if value != expected:
            if not witness:
                return
            raise AssertionError((trace, i, value, expected))
    if not witness:
        raise AssertionError(f"mutant survived replay of {trace}")
    assert {
        "noRace": flags[2], "correctTotal": flags[0] and value[0] == 1,
        "noDeadlock": flags[1], "noInversion": flags[3],
        "neverFirst0": value[8:10] == (1, 0), "neverFirst1": value[8:10] == (0, 1),
        "neverIdle": states[-1]["op"] == "idle" and flags[0] and value[0] == 2,
    }[invariant], (trace, value, flags)


def verify(work, case, original):
    spec_name = f"{original}_spec"
    spec = work / f"{spec_name}.qnt"
    spec.write_bytes((FIXTURES / spec.name).read_bytes())
    mutant = case != original
    for inv in PROPERTIES[case]:
        output = run(work, f"veil-{inv}", [RAVEN, "quint", "verify", spec, "--main", spec_name,
                                           "--invariant", inv], int(mutant))
        if mutant:
            assert f"violated {inv}: veil," in output, output
        else:
            match = re.search(rf"holds {inv}: veil, ([1-9]\d*) states", output)
            assert match, output
            print(f"{case}: Veil exhausted {match[1]} states", flush=True)
    witnesses = PROPERTIES[case] if mutant else ("neverFirst0", "neverFirst1", "neverIdle") if case == "counter" else ()
    for inv in witnesses:
        output = run(work, f"rust-{inv}", ["quint", "run", spec, "--main", spec_name, "--backend", "rust",
                                           "--max-samples", "128", "--n-threads", "1", "--max-steps", "17", "--seed", "47",
                                           "--invariant", inv, "--out-itf", work / f"{inv}-{{seq}}.itf.json"], 1)
        assert "Invariant violated" in output and inv in output, output
        replay_itf(work, inv, work / f"{inv}-0.itf.json")


def scenario(original, run_controls):
    baseline = RUN / original
    source = (FIXTURES / f"{original}.odin.txt").read_text()
    extract(baseline, original, source)
    compile_native(baseline, original)
    env = prove(baseline, original)
    compare_vectors(baseline, original, env)
    if original == "atomic":
        return
    verify(baseline, original, original)
    mutant = {"counter": "racy", "order": "inverted"}[original]
    modified = altered(mutant, source)
    if not run_controls:
        return
    work = RUN / mutant
    extract(work, mutant, modified, baseline)
    compile_native(work, mutant)
    env = prove(work, original, True)
    compare_vectors(work, mutant, env)
    verify(work, mutant, original)
    invariant = "correctTotal" if mutant == "racy" else "noDeadlock"
    replay_itf(work, invariant, ROOT / "tests/regression" / f"schedule-{mutant}.itf.json", label="regression")
    if original == "order":
        spec = baseline / "order_spec.qnt"
        run(baseline, "rust-order-clean", ["quint", "run", spec, "--main", "order_spec", "--backend", "rust",
                                           "--max-samples", "1", "--max-steps", "10", "--seed", "47",
                                           "--out-itf", baseline / "order-clean-{seq}.itf.json"])
        trace = baseline / "order-clean-0.itf.json"
    else:
        trace = baseline / "neverFirst0-0.itf.json"
    replay_itf(work, "clean", trace, witness=False)
    print(f"{mutant}: Veil, Rust replay and the unchanged Lean theorem rejected the control", flush=True)


def refusals():
    work = RUN / "refusals"
    work.mkdir()
    source = (FIXTURES / "counter.odin.txt").read_text()
    malformed = {
        "pc8": (source.replace("t0_3_unlock0", "t0_8_unlock0"), "name"),
        "duplicate-pc": (source + "\n@(raven_thread)\nt0_0_idle :: proc(s: ^State) {}\n", "duplicate PC"),
        "gap": (source.replace("t0_3_unlock0", "t0_4_unlock0"), "missing PC"),
        "third": (source.replace("t1_0_lock0", "t2_0_lock0"), "name"),
        "double": (source.replace("t0_1_read :: proc(s: ^State) { s.l0 = s.x }",
                                  "t0_1_lock0 :: proc(s: ^State) { s.m0 = 1 }"), "double lock"),
        "unowned": (source.replace("t0_0_lock0 :: proc(s: ^State) { s.m0 = 1 }",
                                   "t0_0_unlock0 :: proc(s: ^State) { s.m0 = 0 }"), "without ownership"),
        "held": (source.replace("t0_3_unlock0 :: proc(s: ^State) { s.m0 = 0 }",
                                "t0_3_idle :: proc(s: ^State) {}"), "exits holding"),
        "partial": (source.replace("@(raven_thread)\nt0_0", "t0_0"), "marked worker"),
        "valued": (source.replace("@(raven_thread)", "@(raven_thread = true)", 1), "unique valueless"),
        "duplicate": (source.replace("@(raven_thread)", "@(raven_thread, raven_thread)", 1), "unique valueless"),
        "wrong-owner": (source.replace("s.m0 = 1", "s.m0 = 2"), "does not match"),
        "extra-effect": (source.replace("s.m0 = 1", "s.m0 = 1; s.a = 0"), "does not match"),
        "compound": (source.replace("s.x = s.l0 + 1", "s.x += 1", 1), "unsupported statement"),
        "relaxed": (source.replace("t0_0_lock0", "t0_0_atomic_load_relaxed"), "name"),
        "weak-cas": (source.replace("t0_0_lock0", "t0_0_atomic_compare_exchange_weak"), "name"),
        "dynamic-spawn": (source.replace("s.m0 = 1", "spawn()", 1), "unsupported statement"),
        "os-threads": (source.replace("package workers", 'package workers\nimport "core:thread"'), "E_IMPORT"),
        "foreign": (source + '\nforeign import libc "system:c"\n', "E_FOREIGN"),
        "rawptr": (source.replace("x, a, l0, l1, m0, m1: u8", "x: rawptr, a, l0, l1, m0, m1: u8"), "plain u8"),
    }
    env = {**os.environ, "RAVEN_IR_NO_ODIN_CHECK": "1"}
    for name, (invalid, diagnostic) in malformed.items():
        file = work / f"{name}.odin"
        file.write_text(invalid)
        dest = work / f"{name}.qnt"
        output = run(work, name, [IR, "extract-quint", "--fragment=advanced", file, "-o", dest], 1, env=env)
        assert diagnostic.lower() in output.lower() and re.search(r"\.odin:\d+:\d+:", output), output
        assert not dest.exists(), dest
    corpus = Path("tests/ir_corpus")
    fixture = corpus / "valid/state_update.odin"
    dumped = run(work, "ordinary-dump", [IR, "dump", fixture])
    assert json.loads(dumped) == json.loads((corpus / "golden/state_update.json").read_text())
    for backend, module, suffix in (("quint", "corpus", "qnt"), ("lean", "Corpus", "lean")):
        run(work, f"ordinary-{backend}", [IR, f"check-{backend}", fixture, "--module", module,
                                          corpus / f"backend_golden/state_update.{suffix}"])
    regular = work / "regular.odin"
    regular.write_text(source)
    assert "Unknown attribute" in run(work, "core", [IR, "check", regular], 1)
    uncompilable = work / "compiler.odin"
    uncompilable.write_text(source.replace("s.m0 = 1", 's.m0 = "no"', 1))
    assert "Error:" in run(work, "compiler-gate", [IR, "check", "--fragment=advanced", uncompilable], 1)
    print(f"{len(malformed)} source refusals, core marker refusal and compiler gate", flush=True)


def main():
    global RUN
    started = time.monotonic()
    RUN.mkdir(parents=True, exist_ok=True)
    RUN = RUN.resolve(strict=True) / str(time.time_ns())
    RUN.mkdir()
    for case in WORKERS:
        (RUN / case).mkdir()
    print(f"concurrency evidence: {RUN}", flush=True)
    run_controls = controls()
    with ThreadPoolExecutor(max_workers=3) as pool:
        futures = [pool.submit(scenario, case, run_controls) for case in ("counter", "order", "atomic")]
        futures.append(pool.submit(refusals))
        for future in futures:
            future.result()
    elapsed = time.monotonic() - started
    if not run_controls:
        assert elapsed < 120, f"test:ir-concurrency took {elapsed:.3f}s"
    print(f"bounded concurrency checks passed in {elapsed:.3f}s", flush=True)


if __name__ == "__main__":
    main()
