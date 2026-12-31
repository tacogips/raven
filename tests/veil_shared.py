"""Check the exact wrappers emitted by Raven in batches of independent models."""

import json
import re
import shutil
import sys
import time
from concurrent.futures import ThreadPoolExecutor

from _port_base_common import ROOT, base_env

INTERPOSER = """#!{python} -I
import json, os, shutil, sys
from pathlib import Path
a = sys.argv[1:]
here = Path(__file__).parent
if a[:1] == ["verify"]:
    shutil.copy(a[1], here / "wrapper.qnt")
    good = (here / "defined").exists()
    out = dict(status="ok", exploredStates=1)
    if not good:
        out.update(status="violation", violated=["raven_defined"], trace=[
            dict(id=0, kind="app", opcode="Rec", args=[
                dict(kind="str", value=(here / "variable").read_text()),
                dict(kind="int", value=0)])])
    Path(a[a.index("--out") + 1]).write_text(json.dumps(out))
    sys.exit(0 if good else 1)
os.execv({quint!r}, [{quint!r}, *a])
"""


def wrapper(root, job, command, raven, expect):
    index, (name, declarations, expression, bad, good, operator), defined, interposer = job
    suffix = f"{index}_{defined}"
    work = root / f"case_{suffix}"
    work.mkdir()
    fake = work / "quint"
    fake.write_text(interposer)
    fake.chmod(0o755)
    variable = f"n{suffix}"
    (work / "variable").write_text(variable)
    if defined:
        (work / "defined").touch()
    initial = good if defined else bad
    expression = re.sub(r"\bn\b", variable, expression.replace("{literal}", str(initial)))
    model_name = f"model_{suffix}"
    model = work / f"{model_name}.qnt"
    model.write_text(f"""module {model_name} {{
{declarations}
var {variable}: int
action init = {variable}' = {initial}
action step = {variable}' = {variable}
val safe = {expression}
}}
""")
    env = dict(base_env(), RAVEN_TOOL_QUINT=str(fake))
    result = command(raven, "quint", "verify", model.relative_to(ROOT), "--invariant", "safe", env=env, timeout=1800)
    diagnostic = f"undefined value ({operator} in safe)" if operator else "undefined value"
    expect(result, 0, "holds safe: veil, 1 state") if defined else expect(result, 3, stderr=diagnostic)
    if not defined:
        assert not result.stdout
    module = f"wrapper_{suffix}"
    source = (work / "wrapper.qnt").read_text()
    source, imports = re.subn(r'from "[^"]+"', f'from "./{work.name}/{model_name}"', source)
    assert imports == 1
    assert source.count("module raven_check {") == 1
    (root / f"{module}.qnt").write_text(source.replace("module raven_check {", f"module {module} {{"))
    label = f"{'defined' if defined else 'undefined'}_{name}"
    return module, label, defined


def check_batch(root, rows, command, raven, expect, broken=""):
    body = [f'import {module} as {module} from "./{module}"' for module, _, _ in rows]
    for action, inner in (("start", "raven_init"), ("advance", "raven_step")):
        calls = ", ".join(f"{module}::{inner}" for module, _, _ in rows)
        body.append(f"action {action} = all {{ {calls} }}")
    labels = []
    for module, label, defined in rows:
        term = f"{module}::raven_defined"
        expression = f"{term} and {module}::raven_inv1" if defined else f"not({term})"
        body.append(f"val {label} = {expression}")
        labels.append(label)
    spec = root / "shared.qnt"
    spec.write_text("module shared {\n  " + "\n  ".join(body) + "\n}\n")
    report = root / ("mutant.json" if broken else "report.json")
    result = command(raven, "quint", "verify", spec.relative_to(ROOT), "--backend", "veil", "--main", "shared",
                     "--init", "start", "--step", "advance", "--out", report.relative_to(ROOT), "--invariants", *labels, timeout=1800)
    if result.returncode != int(bool(broken)):
        diagnostic = command("quint", "typecheck", spec, timeout=1800)
        print(diagnostic.stdout + diagnostic.stderr, flush=True)
        if report.exists():
            print(report.read_text(), flush=True)
    expect(result, int(bool(broken)))
    verdict = json.loads(report.read_text())
    if broken:
        assert verdict["status"] == "violation" and verdict["violated"] == [broken], verdict
    else:
        assert verdict["status"] == "ok" and verdict["exploredStates"] == 1, verdict
    return len(labels)


def run(root, operators, positions, command, raven, expect, workers, *, control):
    quint = shutil.which("quint")
    assert quint
    interposer = INTERPOSER.format(python=sys.executable, quint=quint)
    cases = [(f"op_{key}", "", expr, 0, 1, key) for key, expr in operators.items()]
    cases += [(key, *case, "") for key, case in positions.items()]
    count = 0
    start = time.monotonic()
    for offset in range(0, len(cases), 12):
        batch = root / f"batch_{offset}"
        batch.mkdir()
        jobs = [(index, case, defined, interposer)
                for index, case in enumerate(cases[offset:offset + 12]) for defined in (0, 1)]
        with ThreadPoolExecutor(workers) as pool:
            rows = list(pool.map(lambda job: wrapper(batch, job, command, raven, expect), jobs))
        count += check_batch(batch, rows, command, raven, expect)
        if offset == 0 and control:
            module, label, defined = rows[0]
            assert not defined
            path = batch / f"{module}.qnt"
            source, matches = re.subn(r"val raven_defined = .*", "val raven_defined = true", path.read_text())
            assert matches == 1
            path.write_text(source)
            check_batch(batch, rows, command, raven, expect, broken=label)
    assert count == 2 * (len(operators) + len(positions))
    print(f"shared definedness: {count} invariants in {time.monotonic() - start:.1f} s", flush=True)
