"""Typecheck the spec and all native packages using the same Raven collection."""
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
ATTR = "-custom-attribute:raven_checked,raven_wrap"


def check() -> None:
    packages = sorted(p for p in (HERE / "packages").iterdir() if p.is_dir())
    if len(packages) < 10:
        raise RuntimeError("incomplete native corpus")
    for package in [HERE / "spec", *packages]:
        print("Checking", package.name, flush=True)
        subprocess.run(["odin", "check", package, "-no-entry-point",
                        f"-collection:raven={HERE}", ATTR], cwd=HERE, check=True)


if __name__ == "__main__":
    check()
