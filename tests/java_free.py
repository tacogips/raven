"""Run a migrated check and fail if it starts Java."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile


def trap_java(home, env):
    bin_dir = home / "bin"
    bin_dir.mkdir()
    marker = home / "java-started"
    java = bin_dir / "java"
    java.write_text(f"#!{sys.executable} -I\nfrom pathlib import Path\n"
                    f"Path({str(marker)!r}).touch()\nraise SystemExit(99)\n")
    java.chmod(0o755)
    disabled = env.get("MISE_DISABLE_TOOLS", "").split(",")
    if "java" not in disabled:
        disabled.append("java")
    trapped = dict(env, JAVA_HOME=str(home), PATH=str(bin_dir) + os.pathsep + env["PATH"],
                   MISE_DISABLE_TOOLS=",".join(filter(None, disabled)))
    return trapped, marker


def main(argv):
    root = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="java-trap.", dir=root / ".raven") as scratch:
        env, marker = trap_java(Path(scratch), os.environ)
        result = subprocess.run(argv, env=env)
        if marker.exists():
            print(f"Java started during {' '.join(argv)}", file=sys.stderr)
            return 1
        return result.returncode if result.returncode >= 0 else 128 - result.returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
