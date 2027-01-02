"""Deterministically overlap Raven invocations in the build-to-exec gap."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "bin/raven"

# Pause only the first build after the executable has been written. The second
# command must finish before the first can use its binary, with no timing bets.
COMPILER = '''#!/usr/bin/env python3
import os, pathlib, subprocess, sys, time
p = pathlib.Path
subprocess.run([os.environ["REAL_ODIN"], *sys.argv[1:]], check=True)
out = next(a[5:] for a in sys.argv if a.startswith("-out:"))
p(os.environ["OWNER"]).write_text(out)
if os.environ["OWNER"] == "first":
    deadline = time.monotonic() + 30
    while not p("release").exists():
        if time.monotonic() > deadline:
            sys.exit(91)
        time.sleep(0.02)
'''

DRIVER = '''package main
import "core:fmt"
import "core:os"
main :: proc() {
    fmt.println("OWNER")
    if os.get_env_alloc("SHRINK", context.temp_allocator) == "yes" {
        fmt.eprintfln("%s step 0 action OWNER", os.args[1])
        os.exit(1)
    }
}
'''

def overlap(work, args, same_package):
    def launch(owner):
        pkg = "a/replay" if same_package or owner == "first" else "b/replay"
        env = dict(os.environ, OWNER=owner, RAVEN_RUNNER=pkg, RAVEN_BUILD_ROOT=str(work / "output"),
                   REAL_ODIN=shutil.which("odin"), PATH=f"{work}{os.pathsep}{os.environ['PATH']}",
                   SHRINK="yes" if args[0] == "shrink" and owner == "first" else "no")
        env.pop("RAVEN_TOOL_ODIN", None)
        command = args if owner == "first" else ["replay", "trace.json"]
        return subprocess.Popen([CLI, "quint", *command], cwd=work, env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)

    for name in ("release", "first", "second"):
        (work / name).unlink(missing_ok=True)
    first = launch("first")
    try:
        deadline = time.monotonic() + 30
        while not (work / "first").exists():
            if first.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError(first.communicate(timeout=3)[0])
            time.sleep(0.02)
        with launch("second") as second:
            log = second.communicate(timeout=30)[0]
            assert second.returncode == 0 and ("a" if same_package else "b") in log.splitlines(), log
    finally:
        (work / "release").touch()
        log = first.communicate(timeout=30)[0]
    assert (work / ".raven").is_symlink() and (work / ".raven").resolve().parent == work / "output"
    paths = [(work / (work / k).read_text()).resolve() for k in ("first", "second")]
    assert paths[0] != paths[1], f"{args[0]} shared executable {paths[0]}, first output: {log!r}"
    assert first.returncode == 0, log
    if args[0] != "shrink":
        assert "a" in log.splitlines(), log
    for path in paths:
        assert path.is_relative_to((work / ".raven").resolve()) and not path.parent.exists(), path

def main():
    scratch = ROOT / ".raven"
    scratch.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=scratch) as temp:
        work = Path(temp).resolve()
        (work / "odin").write_text(COMPILER)
        (work / "odin").chmod(0o755)
        for name in ("a", "b"):
            pkg = work / name / "replay"
            pkg.mkdir(parents=True)
            (pkg / "main.odin").write_text(DRIVER.replace("OWNER", name))
        (work / "trace.json").write_text('{"vars":[],"states":[{},{}]}')
        (work / "spec.qnt").write_text("module spec { var x: int action init = x\' = 0 action step = x\' = x + 1 val safe = x >= 0 }")
        subprocess.run([CLI, "builds", "prepare"], cwd=work, check=True,
                       env=dict(os.environ, RAVEN_BUILD_ROOT=str(work / "output")))
        overlap(work, ["replay", "trace.json"], False)
        overlap(work, ["replay", "trace.json"], True)
        overlap(work, ["test", "spec.qnt", "safe", "1", "2", "12345"], False)
        overlap(work, ["shrink", "trace.json", "short.json"], False)
        assert (work / "short.json").is_file()
    print("Concurrent Raven runner checks passed")

if __name__ == "__main__":
    main()
