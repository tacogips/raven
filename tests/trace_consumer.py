"""Exercise the synchronous trace consumer through the native CLI."""
import concurrent.futures
import json
import os
from pathlib import Path
import re
import sys
import subprocess
import tempfile
import time

from retention_faults import TOOL, ROOT

with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
    base = Path(tmp).resolve()
    instrumented = TOOL.replace('if mode != "overlap": Path(name + ".args").write_text(json.dumps(args))', 'if mode != "overlap": Path(name + ".args").write_text(json.dumps(args)); Path(name + ".env").write_text(os.environ.get("RAVEN_TRACE_DIR", "missing"))')
    instrumented = instrumented.replace('    Path(pattern.replace("{seq}", "1")).write_text("one")', '    Path(pattern.replace("{seq}", "2" if mode == "numbering" else "1")).write_text("one")')
    instrumented = instrumented.replace('    pattern = args[args.index("--out-itf") + 1]',
                                        '    if args[0] == "typecheck": sys.exit(0)\n    pattern = args[args.index("--out-itf") + 1]')
    instrumented = instrumented.replace('elif name == "odin":', '''    if mode == "simulate-replaced":
        folder = Path(pattern).parent
        folder.rename("original")
        shutil.copytree("original", folder)
    if mode == "simulate-symlink":
        first = Path(pattern.replace("{seq}", "0"))
        first.rename("original")
        first.symlink_to(Path.cwd() / "original")
elif name == "odin":''')
    instrumented = instrumented.replace('    if mode == "extra":', '    if mode == "replayedit": item.write_text("replay edit")\n    if mode == "extra":')
    for name in ("quint", "odin"):
        tool = base / name
        tool.write_text(instrumented)
        tool.chmod(0o755)
    consumer = base / "consumer with spaces"
    consumer.write_text('''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
p = Path(os.environ["RAVEN_TRACE_DIR"])
with Path("called").open("a") as log: log.write(json.dumps([str(p), sys.argv[1:], os.getcwd(), os.environ.get("SENTINEL")]) + "\\n")
assert p.is_absolute() and len(list(p.glob("*.itf.json"))) == 2
neighbor = p.parent / "neighbor-corpus"
neighbor.mkdir(exist_ok=True)
for i in range(2): (neighbor / f"{i}.itf.json").write_text(f"neighbor-{i}")
if os.environ.get("EDIT"): (p / "extra").write_text("evidence")
if os.environ.get("INPLACE"): (p / "0.itf.json").write_text("modified evidence")
if os.environ.get("REPLACE"):
    (p / "0.itf.json").unlink()
    (p / "0.itf.json").symlink_to(p / "1.itf.json")
sys.exit(int(os.environ.get("CONSUMER_EXIT", "0")))
''')
    consumer.chmod(0o755)
    cli = ROOT / "bin/raven"
    project = base / "quint-arguments"
    project.mkdir()
    env = dict(os.environ, PATH=str(base) + os.pathsep + os.environ["PATH"],
               RAVEN_BUILD_ROOT=str(base / "external"), FAULT="ok")
    for args in (["check", "first.qnt", "second.qnt"],
                 ["simulate", "--after-simulate"], ["simulate", "--after-simulate", ""],
                 ["simulate", "x", "safe", "2", "7", "111", "extra", "--after-simulate", consumer]):
        result = subprocess.run([cli, "quint", *args], cwd=project, env=env,
                                capture_output=True, text=True, timeout=30)
        assert result.returncode == 2, (args, result.stdout, result.stderr)
        assert not list(project.iterdir())
        assert not (base / "external").exists()
    for args, spec in (([], "specs/counter.qnt"), (["a spec.qnt"], "a spec.qnt")):
        result = subprocess.run([cli, "quint", "check", *args], cwd=project, env=env,
                                capture_output=True, text=True, timeout=30)
        assert result.returncode == 0, result
        assert json.loads((project / "quint.args").read_text()) == ["typecheck", spec]

    for mode, expected in (("direct", 0), ("linked", 0), ("child-failure", 37), ("missing", 127),
                           ("generator", 16), ("incomplete", 1), ("numbering", 1), ("preextra", 1),
                           ("simulate-replaced", 1), ("simulate-symlink", 1)):
        project = base / f"simulate-{mode}"
        project.mkdir()
        child_env = dict(env, FAULT=mode, SENTINEL="inherited", RAVEN_TRACE_DIR="stale",
                         CONSUMER_EXIT="37" if mode == "child-failure" else "0")
        child_env.pop("RAVEN_RUN_DIR", None)
        if mode == "linked":
            subprocess.run([cli, "builds", "prepare"], cwd=project, env=child_env, check=True)
        program = "raven-simulation-consumer-definitely-missing" if mode == "missing" else consumer
        result = subprocess.run([cli, "quint", "simulate", "a spec.qnt", "safe", "2", "7", "111",
                                 "--after-simulate", program, "", "a b", "--after-simulate"],
                                cwd=project, env=child_env, capture_output=True, text=True, timeout=30)
        assert result.returncode == expected, (mode, result.stdout, result.stderr)
        shown = Path(re.search(r"^ITF directory (.+) \(seed 111\)$", result.stdout, re.M)[1])
        assert shown.is_absolute() if mode != "linked" else shown.parent == Path(".raven")
        folder = (project / shown).resolve()
        assert (folder / "0.itf.json").read_text() == "zero"
        if mode not in ("generator", "incomplete"):
            second = "2.itf.json" if mode == "numbering" else "1.itf.json"
            assert (folder / second).read_text() == "one"
        if mode == "simulate-replaced":
            assert (project / "original/0.itf.json").read_text() == "zero"
        if mode == "simulate-symlink":
            assert (folder / "0.itf.json").is_symlink()
        assert not (project / "odin.args").exists()
        assert (project / "quint.env").read_text() == "stale"
        assert json.loads((project / "quint.args").read_text())[:2] == ["run", "a spec.qnt"]
        if mode in ("direct", "linked", "child-failure"):
            calls = [json.loads(line) for line in (project / "called").read_text().splitlines()]
            assert calls == [[str(folder), ["", "a b", "--after-simulate"], str(project), "inherited"]]
        else:
            assert not (project / "called").exists()

    # PATH lookup must ignore Raven's tool override, including through the alias.
    (base / "raven-quint").symlink_to(ROOT / "bin/raven")
    project = base / "path-alias"
    project.mkdir()
    env = dict(os.environ, PATH=str(base) + os.pathsep + os.environ["PATH"],
               RAVEN_BUILD_ROOT=str(base / "external"), FAULT="ok",
               **{"RAVEN_TOOL_CONSUMER WITH SPACES": "/definitely/missing"})
    env.pop("RAVEN_QUINT_KEEP_ALL", None)
    result = subprocess.run([str(base / "raven-quint"), "test", "x", "safe", "2", "7", "111",
                             "--after-replay", "consumer with spaces", "path argument"],
                            cwd=project, env=env, capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, (result.stdout, result.stderr)
    assert json.loads((project / "called").read_text())[1] == ["path argument"]
    # Zero operands select the existing defaults before parsing the marker.
    default_tools = base / "default-tools"
    default_tools.mkdir()
    dynamic_tool = TOOL.replace('    Path(pattern.replace("{seq}", "0")).write_text("zero")',
                                '    for i in range(10): Path(pattern.replace("{seq}", str(i))).write_text(str(i))\n    sys.exit(0)\n    Path(pattern.replace("{seq}", "0")).write_text("zero")')
    for name in ("quint", "odin"):
        (default_tools / name).write_text(dynamic_tool)
        (default_tools / name).chmod(0o755)
    default_consumer = base / "default-consumer"
    default_consumer.write_text('#!/usr/bin/env python3\nimport os\nfrom pathlib import Path\np = Path(os.environ["RAVEN_TRACE_DIR"])\nassert len(list(p.iterdir())) == 10\nPath("default-called").write_text(str(p))\n')
    default_consumer.chmod(0o755)
    project = base / "defaults"
    project.mkdir()
    default_env = dict(env, PATH=str(default_tools) + os.pathsep + os.environ["PATH"])
    result = subprocess.run([ROOT / "bin/raven", "quint", "test", "--after-replay", default_consumer],
                            cwd=project, env=default_env, capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, (result.stdout, result.stderr)
    generated = json.loads((project / "quint.args").read_text())
    assert generated[1] == "specs/counter.qnt"
    assert all(generated[generated.index(k) + 1] == v for k, v in
               (("--invariant", "safe"), ("--n-traces", "10"), ("--max-steps", "30"), ("--seed", "42")))
    assert not Path((project / "default-called").read_text()).exists()
    for mode, expected in (("success", 0), ("alias", 0), ("failure", 37), ("replay", 19), ("edit", 0), ("replace", 0), ("inplace", 0), ("keep", 0)):
        project = base / mode
        project.mkdir()
        (project / "neighbor-evidence").write_text("untouched")
        env = dict(os.environ, PATH=str(base) + os.pathsep + os.environ["PATH"],
                   RAVEN_BUILD_ROOT=str(base / "external"), FAULT="replay" if mode == "replay" else "ok",
                   SENTINEL="inherited", RAVEN_TRACE_DIR="stale")
        env.pop("RAVEN_QUINT_KEEP_ALL", None)
        if mode == "alias":
            env.pop("RAVEN_BUILD_ROOT", None)
            env["XDG_CONFIG_HOME"] = str(base / "empty-config")
            storage = base / "alias-storage"
            (storage / "builds").mkdir(parents=True)
            (base / "storage-alias").symlink_to(storage, target_is_directory=True)
            (project / ".raven").symlink_to("../storage-alias/builds", target_is_directory=True)
        else:
            subprocess.run([ROOT / "bin/raven", "builds", "prepare"], cwd=project, env=env, check=True)
        if mode == "failure": env["CONSUMER_EXIT"] = "37"
        if mode == "edit": env["EDIT"] = "1"
        if mode == "replace": env["REPLACE"] = "1"
        if mode == "inplace": env["INPLACE"] = "1"
        if mode == "keep": env["RAVEN_QUINT_KEEP_ALL"] = "1"
        args = [str(ROOT / "bin/raven"), "quint", "test", "x", "safe", "2", "7", "111", "--after-replay", str(consumer), "", "a b", "--after-replay"]
        result = subprocess.run(args, cwd=project, env=env, capture_output=True, text=True, timeout=60)
        assert result.returncode == expected, (mode, result.stdout, result.stderr)
        folder = project / re.search(r"ITF directory (.+) \(seed", result.stdout)[1]
        assert folder.exists() == (mode not in ("success", "alias"))
        assert (project / "neighbor-evidence").read_text() == "untouched"
        if mode == "edit":
            assert "cleanup skipped" in result.stderr
            assert (folder / "extra").read_text() == "evidence"
            assert [(folder / f"{i}.itf.json").read_text() for i in range(2)] == ["zero", "one"]
        if mode == "inplace":
            assert (folder / "0.itf.json").read_text() == "modified evidence"
            assert (folder / "1.itf.json").read_text() == "one"
            assert "cleanup skipped" in result.stderr
        if mode == "replace":
            assert "cleanup skipped" in result.stderr
            assert (folder / "0.itf.json").is_symlink()
            assert os.readlink(folder / "0.itf.json") == str(folder.resolve() / "1.itf.json")
            assert (folder / "1.itf.json").read_text() == "one"
        if mode in ("failure", "replay", "keep"):
            assert [(folder / f"{i}.itf.json").read_text() for i in range(2)] == ["zero", "one"]
        assert (project / "quint.env").read_text() == "stale"
        assert (project / "odin.env").read_text() == "stale"
        assert any(p.read_text() == "stale" for p in project.glob("*.env") if p.name not in ("quint.env", "odin.env"))
        if mode != "replay":
            neighbor = folder.parent / "neighbor-corpus"
            assert [(neighbor / f"{i}.itf.json").read_text() for i in range(2)] == ["neighbor-0", "neighbor-1"]
            calls = (project / "called").read_text().splitlines()
            assert len(calls) == 1, calls
            path, argv, cwd, sentinel = json.loads(calls[0])
            assert Path(path).samefile(folder) if folder.exists() else Path(path).is_absolute()
            assert argv == ["", "a b", "--after-replay"] and cwd == str(project) and sentinel == "inherited"
        else:
            assert not (project / "called").exists()
    for suffix in (["--after-replay"], ["--after-replay", ""], ["a", "b", "1", "1", "1", "extra", "--after-replay", str(consumer)]):
        project = base / ("invalid" + str(len(list(base.iterdir()))))
        project.mkdir()
        result = subprocess.run([str(ROOT / "bin/raven"), "quint", "test", *suffix], cwd=project, env=dict(os.environ, PATH=str(base) + os.pathsep + os.environ["PATH"], FAULT="ok"), capture_output=True)
        assert result.returncode == 2 and not (project / ".raven").exists()
        assert not (project / "quint.args").exists() and not (project / "odin.args").exists()
    for mode, keep in ((mode, keep) for mode in ("generator", "incomplete", "build", "preextra", "extra", "file", "link", "dir", "placement", "numbering", "replayedit") for keep in (False, True)):
        project = base / ("guard-" + mode + str(keep))
        project.mkdir()
        env = dict(os.environ, PATH=str(base) + os.pathsep + os.environ["PATH"],
                   RAVEN_BUILD_ROOT=str(base / "external"), FAULT=mode)
        env.pop("RAVEN_QUINT_KEEP_ALL", None)
        if keep: env["RAVEN_QUINT_KEEP_ALL"] = "1"
        subprocess.run([ROOT / "bin/raven", "builds", "prepare"], cwd=project, env=env, check=True)
        result = subprocess.run([str(ROOT / "bin/raven"), "quint", "test", "x", "safe", "2", "7", "111",
                                 "--after-replay", str(consumer)], cwd=project, env=env,
                                capture_output=True, text=True, timeout=60)
        assert result.returncode == (16 if mode == "generator" else 18 if mode == "build" else 1), (mode, result.stdout, result.stderr)
        assert not (project / "called").exists(), mode
        folders = list((project / ".raven").glob("traces.*"))
        assert len(folders) == 1, mode
        folder = folders[0]
        assert (folder / "0.itf.json").read_text() == ("replay edit" if mode == "replayedit" else "zero")
        if mode not in ("generator", "incomplete"):
            assert (folder / ("2.itf.json" if mode == "numbering" else "1.itf.json")).read_text() == "one"
        if mode in ("preextra", "extra"): assert (folder / "notes").read_text() == "mine"
        if mode in ("file", "link"): assert (project / "original").read_text() == "zero"
        if mode == "dir": assert [(project / "original" / f"{i}.itf.json").read_text() for i in range(2)] == ["zero", "one"]
        if mode == "placement":
            originals = list((base / "external").glob(project.name + "-*/traces.*/0.itf.json"))
            assert len(originals) == 1 and [ (originals[0].parent / f"{i}.itf.json").read_text() for i in range(2)] == ["zero", "one"]

    # A native executable receives literal argv, including shell metacharacters.
    project = base / "native-argv"
    project.mkdir()
    env = dict(os.environ, PATH=str(base) + os.pathsep + os.environ["PATH"],
               RAVEN_BUILD_ROOT=str(base / "external"), FAULT="ok")
    env.pop("RAVEN_QUINT_KEEP_ALL", None)
    (base / "native printf with spaces").symlink_to("/usr/bin/printf")
    result = subprocess.run([ROOT / "bin/raven", "quint", "test", "x", "safe", "2", "7", "111",
                             "--after-replay", str(base / "native printf with spaces"), "<%s>", "", "a b", "$(touch forbidden)", "--after-replay"],
                            cwd=project, env=env, capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, (result.stdout, result.stderr)
    assert "<><a b><$(touch forbidden)><--after-replay>" in result.stdout
    assert not (project / "forbidden").exists()

    # A failed lookup must preserve the fully replayed corpus.
    project = base / "missing-program"
    project.mkdir()
    env = dict(os.environ, PATH=str(base) + os.pathsep + os.environ["PATH"],
               RAVEN_BUILD_ROOT=str(base / "external"), FAULT="ok")
    env.pop("RAVEN_QUINT_KEEP_ALL", None)
    result = subprocess.run([str(ROOT / "bin/raven"), "quint", "test", "x", "safe", "2", "7", "111",
                             "--after-replay", "raven-consumer-definitely-missing"],
                            cwd=project, env=env, capture_output=True, text=True, timeout=60)
    assert result.returncode == 127, (result.stdout, result.stderr)
    folder = project / re.search(r"ITF directory (.+) \(seed", result.stdout)[1]
    assert [(folder / f"{i}.itf.json").read_text() for i in range(2)] == ["zero", "one"]

    # Simulation keeps its legacy handling of extra operands, including the test marker.
    for command in ("test", "simulate"):
        project = base / ("plain-" + command)
        project.mkdir()
        env = dict(os.environ, PATH=str(base) + os.pathsep + os.environ["PATH"],
                   RAVEN_BUILD_ROOT=str(base / "external"), FAULT="ok")
        env.pop("RAVEN_QUINT_KEEP_ALL", None)
        suffix = ["x", "safe", "2", "7", "111"]
        if command == "simulate": suffix += ["--after-replay", str(consumer)]
        result = subprocess.run([str(ROOT / "bin/raven"), "quint", command, *suffix],
                                cwd=project, env=env, capture_output=True, text=True, timeout=60)
        assert result.returncode == 0, (result.stdout, result.stderr)
        assert not (project / "called").exists()

# Overlapping consumers inspect the exact corpus handed to each replay while live.
with tempfile.TemporaryDirectory(dir=ROOT / ".raven", prefix="consumer-overlap-") as tmp:
    base = Path(tmp)
    for name in ("quint", "odin"):
        (base / name).write_text(TOOL)
        (base / name).chmod(0o755)
    consumer = base / "inspect"
    consumer.write_text('''#!/usr/bin/env python3
import json, os, time
from pathlib import Path
label = os.environ["LABEL"]
peer = "b" if label == "a" else "a"
folder = Path(os.environ["RAVEN_TRACE_DIR"])
replay = json.loads(Path(label + ".argv").read_text())
assert folder.is_absolute() and folder == Path(replay[0]).resolve().parent
assert sorted(p.name for p in folder.iterdir()) == sorted(f"{i}.itf.json" for i in range(12))
assert all((folder / f"{i}.itf.json").read_text() == label for i in range(12))
with Path(label + ".calls").open("a") as f: f.write(str(folder) + "\\n")
Path(label + ".consumer-ready").touch()
deadline = time.monotonic() + 20
while not Path(peer + ".consumer-ready").exists():
    if time.monotonic() > deadline: raise TimeoutError("peer consumer")
    time.sleep(.02)
assert folder.exists()
''')
    consumer.chmod(0o755)
    for keep in (False, True):
        project = base / str(keep)
        project.mkdir()
        env = dict(os.environ, PATH=str(base) + os.pathsep + os.environ["PATH"],
                   RAVEN_BUILD_ROOT=str(base / "external"), RAVEN_RUNNER="distinct", FAULT="overlap")
        env.pop("RAVEN_QUINT_KEEP_ALL", None)
        if keep: env["RAVEN_QUINT_KEEP_ALL"] = "1"
        subprocess.run([ROOT / "bin/raven", "builds", "prepare"], cwd=project, env=env, check=True)
        def invoke(label):
            result = subprocess.run([ROOT / "bin/raven", "quint", "test", "fixture", "ok", "12", "1", "777",
                                     "--after-replay", consumer], cwd=project, env=dict(env, LABEL=label),
                                    capture_output=True, text=True, timeout=60)
            assert result.returncode == 0, (result.stdout, result.stderr)
            calls = (project / (label + ".calls")).read_text().splitlines()
            assert len(calls) == 1
            folder = Path(calls[0])
            assert folder == (project / re.search(r"ITF directory (.+) \(seed", result.stdout)[1]).resolve()
            assert folder.exists() == keep
            if keep: assert all((folder / f"{i}.itf.json").read_text() == label for i in range(12))
            return folder
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            assert len(set(pool.map(invoke, ("a", "b")))) == 2

# Exercise the actual Quint generator and Odin replay before a native consumer.
with tempfile.TemporaryDirectory(dir=ROOT / ".raven", prefix="consumer-real-") as tmp:
    project = Path(tmp) / "project"
    project.mkdir()
    env = dict(os.environ, RAVEN_BUILD_ROOT=str(Path(tmp) / "external"),
               RAVEN_RUNNER=str(ROOT / "replay"), RAVEN_TRACE_DIR="stale")
    env.pop("RAVEN_QUINT_KEEP_ALL", None)
    consumer = Path(tmp) / "real-consumer"
    consumer.write_text('''#!/usr/bin/env python3
import json, os, time
from pathlib import Path
folder = Path(os.environ["RAVEN_TRACE_DIR"])
files = sorted(folder.iterdir())
assert folder.is_absolute() and len(files) == 2
assert all(p.is_file() and p.name.endswith(".itf.json") for p in files)
assert all(json.loads(p.read_text()) for p in files)
with Path("real-calls").open("a") as log: log.write(str(folder) + "\\n")
Path("real-snapshot").write_text(json.dumps({p.name: p.read_text() for p in files}))
Path("real-ready").touch()
print("RAVEN_TRACE_DIR=" + str(folder), flush=True)
deadline = time.monotonic() + 60
while not Path("release").exists():
    if time.monotonic() > deadline: raise TimeoutError("release")
    time.sleep(.02)
''')
    consumer.chmod(0o755)
    command = [ROOT / "bin/raven", "quint", "test", ROOT / "specs/counter.qnt",
               "safe", "2", "3", "42", "--after-replay", sys.executable, consumer]
    with (project / "stdout").open("w+") as stdout, (project / "stderr").open("w+") as stderr:
        process = subprocess.Popen(command, cwd=project, env=env, stdout=stdout, stderr=stderr, text=True)
        try:
            deadline = time.monotonic() + 180
            while not (project / "real-ready").exists():
                if process.poll() is not None or time.monotonic() > deadline:
                    raise AssertionError("consumer did not reach handoff")
                time.sleep(.02)
            folder = Path((project / "real-calls").read_text().strip())
            snapshot = json.loads((project / "real-snapshot").read_text())
            assert set(snapshot) == {"0.itf.json", "1.itf.json"}
            assert {p.name: p.read_text() for p in folder.iterdir()} == snapshot
            (project / "release").touch()
            process.wait(timeout=180)
        finally:
            if process.poll() is None:
                (project / "release").touch()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
        stdout.seek(0)
        stderr.seek(0)
        result = subprocess.CompletedProcess(command, process.returncode, stdout.read(), stderr.read())
    assert result.returncode == 0, (result.stdout, result.stderr)
    printed = re.search(r"ITF directory (.+) \(seed", result.stdout)
    assert printed and (project / printed[1]).resolve() == folder
    assert "Replayed 2 traces" in result.stdout
    trace = re.search(r"^RAVEN_TRACE_DIR=(.+)$", result.stdout, re.M)
    assert trace and Path(trace[1]).is_absolute() and trace[1] != "stale"
    assert result.stdout.index("Replayed 2 traces") < result.stdout.index("RAVEN_TRACE_DIR=")
    assert (project / "real-calls").read_text().splitlines() == [trace[1]]
    assert not Path(trace[1]).exists()

print("Trace consumer and Quint argument checks passed")
