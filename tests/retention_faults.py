"""Exercise retention when a generator or replay fails or changes its outputs."""
import concurrent.futures
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def fixture_env(tools, **settings):
    env = dict(os.environ, PATH=str(tools) + os.pathsep + os.environ["PATH"], **settings)
    env.pop("RAVEN_TOOL_ODIN", None)
    return env


# A fixed, small corpus makes partial output and post-replay changes deterministic.
TOOL = '''#!/usr/bin/env python3
import json, os, shutil, signal, sys
from pathlib import Path

name = Path(sys.argv[0]).name
args = sys.argv[1:]
mode = os.environ["FAULT"]
if mode != "overlap": Path(name + ".args").write_text(json.dumps(args))
if name == "quint":
    pattern = args[args.index("--out-itf") + 1]
    if mode == "overlap":
        for i in range(12):
            Path(pattern.replace("{seq}", str(i))).write_text(os.environ["LABEL"])
        sys.exit(0)
    Path(pattern.replace("{seq}", "0")).write_text("zero")
    if mode == "generator": sys.exit(16)
    if mode == "incomplete": sys.exit(0)
    Path(pattern.replace("{seq}", "1")).write_text("one")
    if mode == "preextra": (Path(pattern).parent / "notes").write_text("mine")
elif name == "odin":
    if mode == "build": sys.exit(18)
    shutil.copy(__file__, next(a[5:] for a in args if a.startswith("-out:")))
else:
    if mode == "overlap":
        import time
        label = os.environ["LABEL"]
        other = "b" if label == "a" else "a"
        def wait(key):
            deadline = time.monotonic() + 20
            while not Path(other + key).exists():
                if time.monotonic() > deadline: raise TimeoutError(key)
                time.sleep(0.02)
        Path(label + ".argv").write_text(json.dumps(args))
        Path(label + ".ready").touch()
        wait(".ready")
        peer = json.loads(Path(other + ".argv").read_text())
        assert Path(args[0]).parent != Path(peer[0]).parent
        for corpus, owner in ((args, label), (peer, other)):
            folder = Path(corpus[0]).parent
            assert corpus == sorted(str(folder / f"{i}.itf.json") for i in range(12))
            assert all(Path(item).read_text() == owner for item in corpus)
        Path(label + ".done").touch()
        wait(".done")
        sys.exit(0)
    if mode == "interrupt": os.kill(os.getpid(), signal.SIGTERM)
    if mode == "replay": sys.exit(19)
    item = Path(args[0])
    folder = item.parent
    if mode == "extra":
        (folder / "notes").write_text("mine")
    elif mode in ("link", "file"):
        witness = Path.cwd() / "original"
        item.rename(witness)
        if mode == "link": item.symlink_to(witness)
        else: shutil.copy2(witness, item)
    elif mode == "dir":
        folder.rename("original")
        shutil.copytree("original", folder)
    elif mode == "placement":
        link = Path(".raven")
        other = Path.cwd() / "replacement"
        shutil.copytree(link, other)
        link.unlink()
        link.symlink_to(other, target_is_directory=True)
'''


def exercise(base, mode, code):
    project = base / mode
    project.mkdir()
    env = fixture_env(base,
               RAVEN_BUILD_ROOT=str(base / "external volume"), RAVEN_RUNNER="replay", FAULT=mode)
    env.pop("RAVEN_QUINT_KEEP_ALL", None)
    subprocess.run([ROOT / "bin/raven", "builds", "prepare"], cwd=project, env=env, check=True)
    storage = (project / ".raven").resolve()
    args = [ROOT / "bin/raven", "quint", "test", "fixture with spaces.qnt", "ok", "2", "7", "111"]
    result = subprocess.run(args, cwd=project, env=env, capture_output=True, text=True, timeout=30)
    assert result.returncode == code, (mode, result)
    match = re.search(r"^ITF directory (\.raven/traces\.[^ /]+) \(seed 111\)$", result.stdout, re.M)
    assert match, result.stdout
    folder = project / match[1]
    emitted = json.loads((project / "quint.args").read_text())
    assert emitted[0:2] == ["run", args[3]] and emitted[emitted.index("--seed") + 1] == "111"
    assert emitted[emitted.index("--out-itf") + 1] == str(storage / folder.name / "{seq}.itf.json")
    assert (folder / "0.itf.json").read_text() == "zero", mode
    assert (folder / "1.itf.json").exists() == (mode not in ("generator", "incomplete"))
    if mode in ("generator", "incomplete", "build"):
        assert not (project / "replay.args").exists()
    else:
        actual = json.loads((project / "replay.args").read_text())
        assert actual == [str(storage / folder.name / f"{i}.itf.json") for i in range(2)], actual
    if not code:
        assert "cleanup skipped" in result.stderr, (mode, result)
    if mode in ("extra", "preextra"):
        assert (folder / "notes").read_text() == "mine"
    if mode == "link":
        assert (folder / "0.itf.json").is_symlink()
    if mode == "placement":
        assert len(list((base / "external volume").glob(mode + "-*/traces.*/0.itf.json"))) == 1
        return
    # A later success cannot remove earlier failures, interruptions or user data.
    env["FAULT"] = "normal"
    result = subprocess.run(args, cwd=project, env=env, capture_output=True, text=True, timeout=30)
    assert result.returncode == 0, result
    assert list((project / ".raven").glob("traces.*")) == [folder]
    assert (folder / "0.itf.json").read_text() == "zero"


def overlap(base):
    project = base / "two concurrent replays"
    project.mkdir()
    env = fixture_env(base,
               RAVEN_BUILD_ROOT=str(base / "external volume"), RAVEN_RUNNER="distinct", FAULT="overlap")
    env.pop("RAVEN_QUINT_KEEP_ALL", None)
    cli = ROOT / "bin/raven"
    subprocess.run([cli, "builds", "prepare"], cwd=project, env=env, check=True)

    def invoke(label):
        args = [cli, "quint", "test", "fixture", "ok", "12", "1", "777"]
        result = subprocess.run(args, cwd=project, env=dict(env, LABEL=label), capture_output=True,
                                text=True, timeout=35)
        assert result.returncode == 0, result
        folder = Path(json.loads((project / (label + ".argv")).read_text())[0]).parent
        assert f"ITF directory .raven/{folder.name} (seed 777)" in result.stdout
        assert not (project / folder).exists()
        return folder

    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        assert len(set(pool.map(invoke, ("a", "b")))) == 2
    assert not list((project / ".raven").glob("runner.*"))


def main():
    with tempfile.TemporaryDirectory(prefix="trace lifecycle ", dir=ROOT / ".raven") as tmp:
        base = Path(tmp).resolve()
        for tool in ("quint", "odin"):
            (base / tool).write_text(TOOL)
            (base / tool).chmod(0o700)
        overlap(base)
        for mode, code in (("generator", 16), ("incomplete", 1), ("build", 18), ("replay", 19),
                           ("interrupt", 143), ("extra", 0), ("preextra", 0), ("file", 0), ("link", 0),
                           ("dir", 0), ("placement", 0)):
            exercise(base, mode, code)
    print("Trace failure, interruption and ownership regressions passed")


if __name__ == "__main__":
    main()
