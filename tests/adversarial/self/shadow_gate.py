"""Invoke the production semantic checks on a private mutated checkout."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path.cwd() / "tests/self"))
import run
import semantics

if __name__ == "__main__":
    semantics.check(run, fast=True)
    sys.exit(run.finish())
