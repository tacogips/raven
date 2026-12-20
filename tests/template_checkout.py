"""Exercise a reviewed local ign starter in a fresh directory."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TEMPLATE = Path(os.environ.get("RAVEN_TEMPLATE") or ROOT.parent / "ign-template" / "odin-v1").resolve()


def check_sources(project: Path):
    """Detect a missing worker dependency even when the example does not import it."""
    for host in (".agents", ".claude", ".codex"):
        if (project / host / "skills/raven-builds/SKILL.md").read_bytes() != (ROOT / "cli/raven-builds.md").read_bytes():
            raise RuntimeError(f"starter skill drifted from the Raven CLI for {host}")
    for directory in ("cli", "ir", "quint-odin", "lean-odin"):
        for source in (ROOT / directory).rglob("*"):
            if source.suffix not in {".py", ".odin", ".c", ".lean", ".md"} or source.name.endswith("_test.odin"):
                continue
            if "adv_tests" in source.parts or (source.suffix == ".md" and source.name != "raven-builds.md"):
                continue
            rel = source.relative_to(ROOT)
            if source.read_bytes() != (project / rel).read_bytes():
                raise RuntimeError(f"template source has drifted from Raven: {rel}")


def check_generated(project: Path, output: Path):
    link = project / ".raven"
    target = link.resolve(strict=True)
    if not link.is_symlink() or target.parent != output.resolve():
        raise RuntimeError(f"unexpected Raven output directory {target}")
    apalache = project / "_apalache-out"
    if not apalache.is_symlink() or apalache.resolve(strict=True) != target / "_apalache-out":
        raise RuntimeError(f"unexpected Apalache destination {apalache}")
    for file in ("app", "gate.qnt", "grid.qnt", "olean/Gate.olean", "olean/Grid.olean"):
        if not (target / file).is_file() or not (target / file).stat().st_size:
            raise RuntimeError(f"missing generated output {file}")
    if not any(len(list(d.glob("*.itf.json"))) == 10 for d in target.glob("traces.*")):
        raise RuntimeError("missing complete trace directory")
    for name in ("raven", "raven-ir", "raven-lean", "raven-quint"):
        if not os.access(project / "bin" / name, os.X_OK):
            raise RuntimeError(f"missing CLI executable {name}")
    print("Generated project passed with external Raven and Apalache output", flush=True)


def main():
    subprocess.run(["ign", "template", "check", TEMPLATE.name], cwd=TEMPLATE.parent, check=True)
    with tempfile.TemporaryDirectory(prefix="raven starter ") as tmp:
        project = Path(tmp) / "sample"
        project.mkdir()
        output = Path(tmp) / "build output"
        env = dict(os.environ, RAVEN_BUILD_ROOT=str(output))
        for key in ("RAVEN_LEAN_SRC", "RAVEN_LEAN_OLEAN", "RAVEN_LEAN_OUT", "LEAN_PATH"):
            env.pop(key, None)
        subprocess.run(["ign", "checkout", str(TEMPLATE), ".", "--var", "PROJECT_NAME=sample",
                        "--var", "GITHUB_REPOSITORY=user/sample", "--var", "HOMEBREW_TAP=user/tap"],
                       cwd=project, env=env, check=True)
        check_sources(project)
        subprocess.run(["mise", "trust", "mise.toml"], cwd=project, env=env, check=True)
        try:
            subprocess.run(["mise", "install"], cwd=project, env=env, check=True)
            test_env = dict(env, RAVEN_QUINT_KEEP_ALL="1")
            subprocess.run(["mise", "run", "test"], cwd=project, env=test_env, check=True)
            check_generated(project, output)
            env.pop("RAVEN_QUINT_KEEP_ALL", None)
            env.pop("RAVEN_KEEP_TEST_SCRATCH", None)
            active = (project / ".raven").resolve(strict=True)
            kept = {f: f.read_bytes() for f in active.glob("traces.*/*.itf.json")}
            subprocess.run(["bin/raven", "quint", "test"], cwd=project, env=env, check=True)
            if kept != {f: f.read_bytes() for f in active.glob("traces.*/*.itf.json")}:
                raise RuntimeError("default replay leaked traces or touched retained evidence")
            child = "import os; from pathlib import Path; p=Path(os.environ['RAVEN_RUN_DIR']); (p/'fixture').touch(); print(p)"
            launched = subprocess.check_output(["bin/raven", "builds", "run", "--", sys.executable, "-c", child],
                                               cwd=project, env=env, text=True)
            private = Path(launched.strip())
            if private.parent != active or private.exists():
                raise RuntimeError("starter did not reclaim its own private run")
        finally:
            subprocess.run(["mise", "trust", "--untrust", "mise.toml"], cwd=project, env=env, check=True)


if __name__ == "__main__":
    main()
