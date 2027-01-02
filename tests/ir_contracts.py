"""Verify explicit Odin collection policy and modular caller contracts."""

from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

from _lean_path import pin_lean_path

ROOT = Path.cwd()
FIXTURE = ROOT / "tests/ir_contracts"
PROCESS_TIMEOUT = 1800
IR = ROOT / "bin/raven-ir"
RAVEN = ROOT / "bin/raven"
LEAN = ROOT / "bin/raven-lean"
ADV = "--fragment=advanced"
ATTR = "-custom-attribute:raven_checked,raven_wrap,raven_thread"
SPEC = "-collection:raven=tests/parity_native"
TESTS = "-tests:contract_outcomes,contract_pure_collection"
SAMPLES = [(0, 0), (1, 2), (127, 254), (128, 0), (255, 254)]
BACKENDS = (("quint", "contract_model", "contract_model.qnt"),
            ("lean", "ContractModel", "ContractModel.lean"))


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


class Run:
    def __init__(self, start):
        self.deadline = start + 119
        self.env = dict(os.environ)

    def command(self, folder, name, argv, *, status=0, env=None, cwd=ROOT):
        log = folder / f"{name}.log"
        argv = [str(part) for part in argv]
        require(time.monotonic() < self.deadline, f"verification deadline exceeded before {log}")
        start = time.monotonic()
        with log.open("w") as output:
            output.write(shlex.join(argv) + "\n")
            output.flush()
            try:
                process = subprocess.run(argv, cwd=cwd, env=self.env if env is None else env,
                                         stdout=output, stderr=subprocess.STDOUT, timeout=PROCESS_TIMEOUT)
            except (OSError, subprocess.TimeoutExpired) as error:
                output.write(f"\ncommand failed: {error}\n")
                raise
            output.write(f"\nexit {process.returncode} ({time.monotonic() - start:.2f}s)\n")
        body = log.read_text().split("\n", 1)[1].rsplit("\nexit ", 1)[0].strip()
        require(process.returncode == status, f"expected exit {status}, see {log}\n{body[-5000:]}")
        return body


def policy(fixture, manifest=None):
    return [ADV, "--contract-root", f"ioext={fixture / 'opaque'}",
            "--contracts", manifest or fixture / "contracts.json"]


def pure_policy(fixture):
    return [ADV, "--allow-odin", f"mathlib={fixture / 'pure'}"]


def prepare(run, folder, fixture):
    args = [*policy(fixture), fixture / "caller"]
    run.command(folder, "check", [IR, "check", *args])
    obligations = run.command(folder, "obligations", [IR, "obligations", *args])
    for backend, module, name in BACKENDS:
        target = folder / name
        flags = [*args, "--module", module]
        if target.exists():
            run.command(folder, f"before-{backend}", [IR, f"check-{backend}", *flags, target])
        run.command(folder, f"extract-{backend}", [IR, f"extract-{backend}", *flags, "-o", target])
        run.command(folder, f"fresh-{backend}", [IR, f"check-{backend}", *flags, target])
    shutil.copyfile(FIXTURE / "contracts_spec.qnt", folder / "contracts_spec.qnt")
    shutil.copyfile(FIXTURE / "ContractProofs.lean", folder / "ContractProofs.lean")
    return obligations


def check_assumptions(obligations, manifest):
    digest = hashlib.sha256(manifest.read_bytes()).hexdigest()
    rows = re.findall(r"^.*: assumes (.+)$", obligations, re.MULTILINE)
    expected = [("ioext:reader", ""), *[("ioext:reader.fetch", " choice=0")] * 3,
                ("ioext:reader.ready", " choice=0"), ("ioext:reader.ready", " choice=1"),
                ("ioext:reader.echo", "")]
    require(rows == [f"{name} sha256={digest}{choice}" for name, choice in expected], obligations)
    require(obligations.count(": Requires ioext:reader.fetch") == 3, obligations)


def prove(run, folder, mutant=False):
    env = {**run.env, "LEAN_PATH": str(folder)}
    run.command(folder, "compile-lean", ["lean", "-DwarningAsError=true", "-o",
                "ContractModel.olean", "ContractModel.lean"], env=env, cwd=folder)
    run.command(folder, "audit-model", [LEAN, "audit-file", "defs", "ContractModel.lean"], env=env, cwd=folder)
    result = run.command(folder, "prove", [LEAN, "prove", "ContractProofs.lean"],
                         status=1 if mutant else 0, env=env, cwd=folder)
    if mutant:
        lines = (folder / "ContractProofs.lean").read_text().splitlines()
        first = next(i for i, line in enumerate(lines, 1) if line.startswith("theorem apply_ok "))
        last = lines.index("", first - 1)
        errors = [line for line in result.splitlines() if "error:" in line]
        require(errors and all(
            (match := re.search(r"ContractProofs\.lean:(\d+):\d+: error: (.*)", line))
            and first <= int(match[1]) <= last
            and any(reason in match[2] for reason in ("rfl", "unsolved goals", "not definitionally equal"))
            for line in errors
        ), result)


def veil(run, folder, invariant, violation=False):
    result = run.command(folder, f"veil-{invariant}", [RAVEN, "quint", "verify",
                         folder / "contracts_spec.qnt", "--backend", "veil", "--invariant",
                         invariant, "--max-steps", "2", "--verbosity", "2"], status=int(violation))
    if not violation:
        require(re.search(r"\[Veil\] Explored [1-9]\d* states and [1-9]\d* transitions", result)
                and "No violation found" in result, result)
        return ""
    states = re.findall(r"\[State \d+\]\s*\{(.*?)\n\}", result, re.DOTALL)
    require("found a counterexample" in result and len(states) == 2, result)
    return states[-1]


def reachability(run, folder, invariant, first):
    result = run.command(folder, f"reach-{invariant}", ["quint", "run", folder / "contracts_spec.qnt",
                         "--backend", "rust", "--invariant", invariant, "--max-steps", "2",
                         "--max-samples", "512", "--seed", "7", "--verbosity", "3"], status=1)
    states = re.findall(r"\[State \d+\]\s*\{(.*?)\n\}", result, re.DOTALL)
    require("violation" in result and len(states) >= 2, result)
    witness_row(states[-1], first=first, fault="", digit=9, returned=7 if first else 3)


def witness_row(row, *, first, fault, digit, returned=None):
    fields = [f"first: {str(first).lower()}", f'fault: "{fault}"', 'operation: "apply"',
              "previous: { digit: 4 }", f"current: {{ digit: {digit} }}"]
    if returned is not None:
        fields.append(f"returned: {returned},")
    require(all(field in row for field in fields), row)


def build_native(run, folder, fixture):
    binary = folder / "native-check"
    flags = [f"-collection:callers={fixture}", f"-collection:ioext={fixture / 'opaque'}",
             f"-collection:mathlib={FIXTURE / 'pure'}", f"-collection:sources={FIXTURE}"]
    pkg = FIXTURE / "native"
    run.command(folder, "native-check", ["odin", "check", pkg, "-vet", *flags])
    run.command(folder, "native-build", ["odin", "build", pkg, "-o:none", f"-out:{binary}", *flags])
    return binary


def unit_build(run, folder):
    binary = folder / "evaluator"
    pkg = ROOT / "ir/adv_tests"
    flags = [ATTR, SPEC, "-collection:advc=tests/adv_corpus", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
    run.command(folder, "evaluator-check", ["odin", "check", pkg, "-no-entry-point", *flags])
    run.command(folder, "evaluator-run", ["odin", "test", pkg, "-keep-executable", "-o:none", f"-out:{binary}", *flags, "--", TESTS])
    return binary


def native_clean(run, folder):
    binary = build_native(run, folder, FIXTURE)
    data = run.command(folder, "conformance", [binary, "conformance"])
    require(data.splitlines() == [f"{x} {y}" for x, y in SAMPLES], data)
    for first in (False, True):
        choice = str(first).lower()
        row = run.command(folder, f"native-{choice}", [binary, choice, "4"])
        require(row == f"9 {7 if first else 3} 0", row)


def pure_backends(run, folder):
    args = [*pure_policy(FIXTURE), FIXTURE / "pure_caller"]
    run.command(folder, "pure-check", [IR, "check", *args])
    obligations = run.command(folder, "pure-obligations", [IR, "obligations", *args])
    require("assumes" not in obligations, obligations)
    qmodule = folder / "pure_model.qnt"
    lmodule = folder / "PureModel.lean"
    run.command(folder, "pure-quint", [IR, "extract-quint", *args, "--module", "pure_model", "-o", qmodule])
    run.command(folder, "pure-lean", [IR, "extract-lean", *args, "--module", "PureModel", "-o", lmodule])
    run.command(folder, "pure-quint-fresh", [IR, "check-quint", *args, "--module", "pure_model", qmodule])
    run.command(folder, "pure-lean-fresh", [IR, "check-lean", *args, "--module", "PureModel", lmodule])
    # Exercise the source-only native generator with a collection-qualified value type.
    driver = folder / "generated-driver"
    run.command(folder, "pure-native-vectors", [IR, "quint-vectors", *args, "--module", "pure_model", "--count", "1",
                "--native", driver, "--native-import", "sources:pure_caller", "-o", folder / "pure_vectors.qnt"])
    require('import d1 "mathlib:double"' in driver.with_suffix(".odin").read_text(), "lost native collection label")
    native_flags = ["-file", f"-collection:sources={FIXTURE}", f"-collection:mathlib={FIXTURE / 'pure'}"]
    run.command(folder, "pure-vector-driver-check", ["odin", "check", driver.with_suffix(".odin"), *native_flags])
    run.command(folder, "pure-vector-driver-build", ["odin", "build", driver.with_suffix(".odin"), "-o:none",
                f"-out:{driver}", *native_flags])
    actual = run.command(folder, "pure-vector-driver-run", [driver, "all"])
    require(actual == driver.with_suffix(".expected").read_text().strip(), actual)

    qtest = folder / "pure_samples.qnt"
    qsamples = ",\n    ".join(f'twice({{ value: {x} }}) == {{ ret: {y}, fault: "" }}' for x, y in SAMPLES)
    qtest.write_text('module pure_samples {\n  import pure_model.* from "./pure_model"\n'
                     f'  run wrapsTest = all {{\n    {qsamples},\n  }}\n}}\n')
    run.command(folder, "pure-quint-samples", ["quint", "test", qtest, "--backend", "rust", "--main", "pure_samples"])
    env = {**run.env, "LEAN_PATH": str(folder)}
    run.command(folder, "compile-pure-lean", ["lean", "-DwarningAsError=true", "-o", "PureModel.olean", lmodule.name],
                env=env, cwd=folder)
    ltest = folder / "PureSamples.lean"
    ltest.write_text("import PureModel\n\nopen PureModel\n" + "".join(
        f"example : twice ⟨{x}⟩ = .ok {y} := by rfl\n" for x, y in SAMPLES))
    run.command(folder, "pure-lean-samples", ["lean", "-DwarningAsError=true", ltest.name], env=env, cwd=folder)


def refuse(run, folder, name, flags, diagnostic, *, bypass=True, status=1):
    env = {**run.env, "RAVEN_IR_NO_ODIN_CHECK": "1"} if bypass else run.env
    result = run.command(folder, name, [IR, "check", *flags], status=status, env=env)
    require(diagnostic in result, result)


def refusals(run, folder):
    cases = folder / "refusals"
    cases.mkdir()
    app = cases / "app"
    app.mkdir()
    source = app / "app.odin"
    real = FIXTURE / "caller"
    bypass = [ADV, app]
    for name, imp in (("vendor-default", "vendor:example"), ("unknown-collection", "missing:double")):
        source.write_text(f'package app\nimport "{imp}"\n')
        refuse(run, cases, name, bypass, "E_IMPORT")

    shutil.copytree(FIXTURE / "pure", cases / "pure")
    source.write_text('package app\nimport "mathlib:double"\nf :: proc(x: double.Byte) -> u8 { return double.twice(x) }\n')
    flags = [*pure_policy(cases), app]
    pure = cases / "pure/double/double.odin"
    original = pure.read_text()
    pure.write_text(original + "\nunsupported: u8\n")
    refuse(run, cases, "pure-unsupported", flags, "E_GLOBAL_VAR", bypass=False)
    pure.write_text(original.replace("package double\n", 'package double\nimport "../../outside"\n'))
    refuse(run, cases, "transitive-escape", flags, "E_IMPORT")
    pure.write_text(original)
    (cases / "pure/link").symlink_to("double", target_is_directory=True)
    source.write_text('package app\nimport "mathlib:link"\n')
    refuse(run, cases, "symlink", flags, "E_IMPORT")
    source.write_text('package app\nimport "../pure/double"\n')
    refuse(run, cases, "relative-crossing", flags, "E_IMPORT")
    refuse(run, cases, "wrong-vendor-root", [ADV, "--allow-odin", f"vendor={cases / 'pure'}", app],
           "active Odin vendor", status=2)
    refuse(run, cases, "core-policy", ["--fragment=core", "--allow-odin", f"mathlib={cases / 'pure'}", app],
           "requires --fragment=advanced", status=2)
    refuse(run, cases, "duplicate-root", [*flags, "--allow-odin", f"mathlib={cases / 'pure'}", app],
           "duplicate collection", status=2)

    source.write_text("package app\nf :: proc() -> u8 { return 1 }\n")
    compiler_root = Path(run.command(cases, "odin-root", ["odin", "root"]))
    run.command(cases, "active-vendor-root", [IR, "check", ADV, "--allow-odin",
                f"vendor={compiler_root / 'vendor'}", app])
    override = {**run.env, "RAVEN_ODIN_FLAGS": f'-collection:mathlib="{FIXTURE / "pure"}"'}
    conflict = run.command(cases, "competing-collection", [IR, "check", *flags], status=2, env=override)
    require("competing collection override" in conflict, conflict)

    original_manifest = (FIXTURE / "contracts.json").read_text()
    manifest = cases / "manifest.json"
    malformed = {
        "duplicate-key": (original_manifest.replace('"version": 1', '"version": 1, "\\u0076ersion": 1'), "$.version"),
        "malformed-outcome": (original_manifest.replace('"try_identity"', '"other"'), ".outcome"),
        "nonempty-effect": (original_manifest.replace('"writes": []', '"writes": ["state"]'), ".writes"),
        "bad-shape": (original_manifest.replace('"version": 1', '"version": true'), "$.version"),
        "trailing-data": (original_manifest + "null", "trailing JSON"),
        "slot-mismatch": (original_manifest.replace('"apply": 1', '"apply": 2'), "declared 2 choice slots"),
    }
    for name, (text, message) in malformed.items():
        manifest.write_text(text)
        result = run.command(cases, name, [IR, "check", *policy(FIXTURE, manifest), real], status=1)
        require("E_CONTRACT" in result and message in result, result)

    manifest_spec = json.loads(original_manifest)
    for name, declaration, choices, diagnostic, skip in (
        ("undeclared", "f :: proc() -> u8 { return reader.undeclared() }", {}, "E_IMPORT", False),
        ("wrong-type", "f :: proc() -> u8 { return reader.echo(true) }", {}, "E_TYPE_MISMATCH", True),
        ("wrong-arity", "f :: proc() -> u8 { return reader.echo(1, 2) }", {}, "E_ARITY", True),
        ("loop-reuse", "f :: proc() -> bool { for reader.ready() {}\n return false }", {"f": 1}, "E_CONTRACT", True),
        ("slot-injection", "f :: proc() -> bool { return reader.ready(true) }", {"f": 1}, "E_ARITY", True),
        ("host-slot", "f :: proc(RvnChoice0: bool) -> bool { return RvnChoice0 }", {}, "E_CONTRACT", True),
        ("entry-inbound", "f :: proc() -> bool { return reader.ready() }\n"
         "g :: proc() -> bool { return f(true) }", {"f": 1}, "E_CONTRACT", True),
    ):
        source.write_text('package app\nimport "ioext:reader"\n' + declaration + "\n")
        manifest.write_text(json.dumps({**manifest_spec, "choices": choices}))
        refuse(run, cases, name, [*policy(FIXTURE, manifest), app], diagnostic, bypass=skip)

    source.write_text('package app\nimport "ioext:reader"\nf :: proc(x: reader.Result) -> u8 { return x.value }\n')
    manifest.write_text(json.dumps({**manifest_spec, "choices": {}}))
    obligations = run.command(cases, "type-only", [IR, "obligations", *policy(FIXTURE, manifest), app])
    require(obligations.count(": assumes ioext:reader sha256=") == 1, obligations)
    for backend, module, model in BACKENDS:
        manifest.write_text(original_manifest.replace('"x", "!=", 0', '"x", "!=", 1'))
        result = run.command(cases, f"stale-{backend}", [IR, f"check-{backend}", *policy(FIXTURE, manifest),
                             "--module", module, real, folder / model], status=1)
        require("stale" in result and "rejected" not in result, result)
    samples = cases / "contract-vectors.qnt"
    run.command(cases, "model-only-contract-vectors", [IR, "quint-vectors", *policy(FIXTURE), real,
                "--module", "contract_model", "--count", "1", "-o", samples])
    require("independent(" in samples.read_text(), "expanded choices missing from model vectors")
    native = cases / "refused-native"
    out = cases / "refused.qnt"
    run.command(cases, "native-contract-refusal", [IR, "quint-vectors", *policy(FIXTURE), real,
                "--native", native, "--native-import", "callers:caller", "-o", out], status=2)
    require(not out.exists() and not native.with_suffix(".odin").exists() and
            not native.with_suffix(".expected").exists(), "contract vectors published native outputs")


def mutant(run, folder, unit, name, before, after):
    variant = folder / name
    variant.mkdir()
    for directory in ("caller", "opaque"):
        shutil.copytree(FIXTURE / directory, variant / directory)
    shutil.copyfile(FIXTURE / "contracts.json", variant / "contracts.json")
    source = variant / "caller/caller.odin"
    text = source.read_text()
    require(text.count(before) == 1, f"ambiguous {name} control")
    source.write_text(text.replace(before, after))
    prepare(run, variant, variant)
    prove(run, variant, mutant=True)
    row = veil(run, variant, "applyOk", violation=True)
    if name == "leak":
        require('fault: "Memory_Leak"' in row and "previous: { digit: 4 }" in row
                and "current: { digit: 4 }" in row, row)
    else:
        witness_row(row, first=False, fault="", digit=9, returned=7)
    first = re.search(r"^  first: (true|false),$", row, re.MULTILINE)
    previous = re.search(r"^  previous: \{ digit: (\d+) \},$", row, re.MULTILINE)
    require(first is not None and previous is not None, row)
    binary = build_native(run, variant, variant)
    inputs = (first[1], int(previous[1]))
    observed = run.command(variant, "native-veil-witness", [binary, *inputs])
    native_result = 7 if name == "failure" or first[1] == "true" else 3
    require(observed == f"9 {native_result} {int(name == 'leak')}", observed)
    replay = json.loads((FIXTURE / "witnesses" / f"{name}.json").read_text())
    require(replay["operation"] == "apply", replay)
    observed = run.command(variant, "native-minimized-witness",
                           [binary, str(replay["first"]).lower(), replay["digit"]])
    require(observed == ("9 3 1" if name == "leak" else "9 7 0"), observed)
    env = {**run.env, "RAVEN_CONTRACT_FIXTURE": str(variant), "RAVEN_CONTRACT_VARIANT": name}
    run.command(variant, "evaluator-mutant", [unit, "-tests:contract_outcomes"], env=env)


def bad_native(run, folder):
    variant = folder / "bad-native"
    variant.mkdir()
    for directory in ("caller", "opaque"):
        shutil.copytree(FIXTURE / directory, variant / directory)
    source = variant / "opaque/reader/reader.odin"
    source.write_text(source.read_text().replace("value = x, ok = true", "value = 8 if x == 7 else x, ok = true"))
    binary = build_native(run, variant, variant)
    output = run.command(variant, "bad-conformance", [binary, "conformance"], status=1)
    require("fetch relation failed: input=7 success=true" in output, output)


def main():
    require(sys.version_info[:2] == (3, 13), "use the pinned Python 3.13")
    start = time.monotonic()
    folder = Path(tempfile.mkdtemp(prefix="ir-contracts-", dir=(ROOT / ".raven").resolve()))
    print(f"contract verification logs: {folder}", flush=True)
    run = Run(start)
    distribution = run.command(folder, "lean-toolchain", ["mise", "where", "github:leanprover/lean4"])
    pin_lean_path(run.env, distribution, ROOT)
    run.command(folder, "existing-quint", [IR, "check-quint", "examples/bounded_layout",
                "specs/extracted/bounded_layout.qnt"])
    run.command(folder, "existing-lean", [IR, "check-lean", "ir/kernel", "--module", "IrKernel",
                "proofs/self/IrKernelExtracted.lean"])
    check_assumptions(prepare(run, folder, FIXTURE), FIXTURE / "contracts.json")
    with ThreadPoolExecutor(max_workers=3) as workers:
        unit = workers.submit(unit_build, run, folder)
        lean = workers.submit(prove, run, folder)
        safe = workers.submit(veil, run, folder, "safe")
        jobs = [
            workers.submit(native_clean, run, folder),
            workers.submit(pure_backends, run, folder),
            workers.submit(refusals, run, folder),
            workers.submit(bad_native, run, folder),
            workers.submit(reachability, run, folder, "unreachableSuccess", True),
            workers.submit(reachability, run, folder, "unreachableFailure", False),
        ]
        unit.result()
        lean.result()
        jobs[0].result()
        leak = workers.submit(mutant, run, folder, unit.result(), "leak", "    defer free(allocation)\n", "")
        failure = workers.submit(mutant, run, folder, unit.result(), "failure", "return 3", "return 7")
        for check in (safe, *jobs[1:], leak, failure):
            check.result()
    elapsed = time.monotonic() - start
    require(time.monotonic() < run.deadline, f"contract verification exceeded deadline ({elapsed:.2f}s)")
    print(f"contract verification passed in {elapsed:.2f}s", flush=True)


if __name__ == "__main__":
    main()
