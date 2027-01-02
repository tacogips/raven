"""Boundary, allocation and failure checks for custom Quint runner isolation.

Independent of tests/runner_isolation.py (the overlap barrier). Uses a fake `odin`
that records its argv and whether the -out directory already existed, then writes a
python "runner" that also records the probes of a shrink.
Requires `mise run build:cli` first (bin/raven).
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "bin/raven"

RUNNER_SRC = (
    "#!/usr/bin/env python3\n"
    "import json, os, sys\n"
    "if sys.argv[1].endswith('case.json'):\n"
    "    with open(os.environ['LOG'], 'a') as f:\n"
    "        f.write(json.dumps({'probe': sys.argv[0], 'bin': os.environ.get('RAVEN_RUNNER_BIN'), 'callback': os.environ.get('RAVEN_PREPARE_CALLBACK')}) + '\\n')\n"
    "    if os.environ.get('SHRINK_PASS'): sys.exit(0)\n"
    "    print(sys.argv[1] + ' step 0 action A', file=sys.stderr)\n"
    "    sys.exit(1)\n"
    "print(json.dumps({'bin': sys.argv[0], 'args': sys.argv[1:]}))\n"
    "sys.exit(int(os.environ.get('RUNNER_EXIT', '0')))\n"
)

FAKE_ODIN = '''#!/usr/bin/env python3
import json, os, pathlib, sys
out = next(a[5:] for a in sys.argv if a.startswith("-out:"))
rec = {"argv": sys.argv[1:], "dir_existed": pathlib.Path(out).parent.is_dir()}
with open(os.environ["LOG"], "a") as f:
    f.write(json.dumps(rec) + "\\n")
if os.environ.get("ODIN_MODE") == "partial_fail":
    pathlib.Path(out).write_text("partial")
    sys.exit(3)
pathlib.Path(out).write_text(%r)
os.chmod(out, 0o755)
''' % RUNNER_SRC

def run(work, args, **env):
    # Isolate the runner defaults and select the fixture compiler through PATH.
    base = os.environ.copy()
    for key in ("RAVEN_RUNNER", "RAVEN_RUNNER_BIN", "RAVEN_BUILD_ROOT", "RAVEN_TOOL_ODIN"):
        base.pop(key, None)
    full = dict(base, HOME=str(work), XDG_CONFIG_HOME=str(work / "config"),
                LOG=str(work / "log"), PATH=f"{work}{os.pathsep}{os.environ['PATH']}", **env)
    return subprocess.run([CLI, "quint", *args], cwd=work, env=full, text=True,
                          capture_output=True, timeout=60)


def records(work):
    log = work / "log"
    out = [json.loads(l) for l in log.read_text().splitlines()] if log.exists() else []
    log.unlink(missing_ok=True)
    return out


def scratch(work):
    return sorted(p.name for p in (work / ".raven").iterdir() if p.name.startswith("runner."))


def main():
    base = ROOT / ".raven"
    base.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=base) as temp:
        work = Path(temp).resolve()
        for name, src in (("odin", FAKE_ODIN),):
            (work / name).write_text(src)
            (work / name).chmod(0o755)
        (work / "t.json").write_text('{"states":[{}]}')
        (work / ".raven").mkdir()
        # Preseeded siblings that must survive every invocation.
        (work / ".raven/runner.keep").mkdir()
        (work / ".raven/runner.keep/runner_replay").write_text("old")
        (work / ".raven/replay").write_text("stage1")
        (work / ".raven/runner_replay").write_text("legacy")
        seeded = {".raven/runner.keep/runner_replay": "old", ".raven/replay": "stage1",
                  ".raven/runner_replay": "legacy"}

        def survivors(default_built=False):
            for rel, text in seeded.items():
                if default_built and rel == ".raven/replay":
                    continue  # the default route legitimately rebuilds it
                assert (work / rel).read_text() == text, f"sibling {rel} touched"

        # Boundary packages: exact argv, one direct child of .raven, unchanged leaf, cleanup.
        for pkg, leaf in [("odin/jobs/replay", "runner_replay"), ("pk gs/my run/", "runner_my run"),
                          ("/abs/x", "runner_x"), ("../up/y", "runner_y"), ("./replay", "runner_replay"),
                          ("a/b/", "runner_b"), ("..", "runner_..")]:
            r = run(work, ["replay", "t.json", "", "-x", "a b"], RAVEN_RUNNER=pkg)
            (rec,) = records(work)
            out = rec["argv"][-1]
            assert rec["argv"][:2] == ["build", pkg] and out.startswith(f"-out:{work / '.raven/runner.'}"), (pkg, rec)
            parent, _, name = out[5:].rpartition("/")
            assert name == leaf and Path(parent).parent == work / ".raven", (pkg, out)
            assert rec["dir_existed"], f"{pkg}: dir not reserved before compiler"
            assert r.returncode == 0, (pkg, r.stderr)
            got = json.loads(r.stdout)
            assert got["args"] == ["t.json", "", "-x", "a b"], (pkg, got)
            assert got["bin"] == out[5:], (pkg, got, out)
            assert scratch(work) == ["runner.keep"], (pkg, scratch(work))
            survivors()

        # Implicit shrink: the probes run the built runner, see it in RAVEN_RUNNER_BIN, cleanup.
        r = run(work, ["shrink", "t.json", "o.json"], RAVEN_RUNNER="a/replay", RAVEN_PREPARE_CALLBACK="inherited-callback")
        assert r.returncode == 0, r.stderr
        build, *probes = records(work)
        assert probes, "the built runner was not probed"
        for probe in probes:
            assert probe["probe"] == probe["bin"] == build["argv"][-1][5:], (probe, build)
            assert not probe["callback"], probe
        assert (work / "o.json").read_text() == '{"states":[{}]}\n'
        (work / "o.json").unlink()
        assert scratch(work) == ["runner.keep"]
        r = run(work, ["shrink", "t.json", "o.json"], RAVEN_RUNNER="a/replay", SHRINK_PASS="1")
        assert r.returncode == 1 and "Trace passes replay" in r.stderr, (r.returncode, r.stderr)
        assert not (work / "o.json").exists()
        assert scratch(work) == ["runner.keep"]
        records(work)

        # Sequential replay with the same package leaves nothing behind.
        run(work, ["replay", "t.json"], RAVEN_RUNNER="a/replay")
        assert scratch(work) == ["runner.keep"]
        records(work)
        survivors()

        # Default routes keep the Stage 1 path and create no scratch directory.
        for env in ({}, {"RAVEN_RUNNER": ""}, {"RAVEN_RUNNER": "replay"}):
            run(work, ["replay", "t.json"], **env)
            (rec,) = records(work)
            assert rec["argv"] == ["build", "replay", f"-out:{work / '.raven/replay'}"], rec
            assert scratch(work) == ["runner.keep"]
            survivors(default_built=True)

        # Build failure: partial output, exit 3, no consumer, no leftover.
        r = run(work, ["replay", "t.json"], RAVEN_RUNNER="a/replay", ODIN_MODE="partial_fail")
        assert r.returncode == 3, (r.returncode, r.stderr)
        assert r.stdout == ""
        assert scratch(work) == ["runner.keep"]
        records(work)

        # Consumer failure keeps its status and still cleans up.
        r = run(work, ["replay", "t.json"], RAVEN_RUNNER="a/replay", RUNNER_EXIT="4")
        assert r.returncode == 4, r.returncode
        assert scratch(work) == ["runner.keep"]
        records(work)

        # Read-only .raven: reservation fails, no build, no fallback.
        (work / ".raven").chmod(0o555)
        try:
            if os.access(work / ".raven", os.W_OK):
                print("skip read-only check: directory still writable (privileged user)")
            else:
                r = run(work, ["replay", "t.json"], RAVEN_RUNNER="a/replay")
                assert r.returncode == 1 and "cannot create a runner directory under .raven:" in r.stderr, (
                    r.returncode, r.stderr)
                assert records(work) == []
        finally:
            (work / ".raven").chmod(0o755)

        # Allocation failure: .raven unusable as a directory => placement diagnostic, no build.
        shutil.rmtree(work / ".raven")
        (work / ".raven").write_text("file")
        r = run(work, ["replay", "t.json"], RAVEN_RUNNER="a/replay")
        assert r.returncode == 1 and "conflicts with expected output" in r.stderr and ".raven" in r.stderr, (r.returncode, r.stderr)
        assert (work / ".raven").read_text() == "file"
        assert records(work) == []
    print("Runner isolation matrix checks passed")


if __name__ == "__main__":
    main()
