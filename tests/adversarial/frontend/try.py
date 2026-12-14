#!/usr/bin/env python3
"""Developer helper: the three measurements of one differential fixture.

    mise exec -- python tests/adversarial/frontend/try.py FIXTURE_NAME [--checked]

Prints the Odin gate output, then a diff of native output against the
production evaluator (empty diff = agreement). Scratch files go to
.raven/fable-frontend-scratch-py (the shell original used
.raven/fable-frontend-scratch). Exit: 3 if the probe does not build,
otherwise the status of the final diff (0 agree, 1 differ).
"""

from __future__ import annotations

import difflib
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
os.chdir(ROOT)
FLAGS = ["-custom-attribute:raven_checked,raven_wrap"]


def run(argv: list[object], out=None) -> int:
    cp = subprocess.run([str(a) for a in argv], stdout=out if out else subprocess.PIPE,
                        stderr=subprocess.STDOUT, check=False)
    run.captured = b"" if out else cp.stdout  # type: ignore[attr-defined]
    return cp.returncode if cp.returncode >= 0 else 128 - cp.returncode


def show_head(argv: list[object], n: int = 20) -> None:
    run(argv)
    for line in run.captured.decode("utf-8", "replace").splitlines()[:n]:  # type: ignore[attr-defined]
        print(line)


def main(args: list[str]) -> int:
    if not args:
        print("usage: try.py FIXTURE_NAME [--checked]", file=sys.stderr)
        return 2
    d = Path("tests/adversarial/frontend/fixtures") / args[0]
    extra = [args[1]] if len(args) > 1 and args[1] else []
    t = Path(".raven/fable-frontend-scratch-py")
    t.mkdir(parents=True, exist_ok=True)
    st = run(["odin", "build", "tests/adversarial/frontend/probe", f"-out:{t / 'probe'}", "-o:minimal", *FLAGS])
    sys.stdout.write(run.captured.decode("utf-8", "replace"))  # type: ignore[attr-defined]
    if st != 0:
        return 3
    print("--- gate (odin check)")
    show_head(["odin", "check", d / "case.odin", "-file", "-no-entry-point", *FLAGS])
    print("--- native build")
    show_head(["odin", "build", d, f"-out:{t / 'native'}", "-o:none", *FLAGS])
    with open(t / "native.out", "wb") as fh:
        st = run([t / "native"], out=fh)
    print(f"native exit={st}")
    with open(t / "raven.out", "wb") as fh:
        st = run([t / "probe", "eval", *extra, d / "case.odin", d / "calls.txt"], out=fh)
    print(f"probe exit={st}")
    print("--- diff native(<) raven(>)")
    a = (t / "native.out").read_text(encoding="utf-8", errors="replace").splitlines()
    b = (t / "raven.out").read_text(encoding="utf-8", errors="replace").splitlines()
    changed = [x for x in difflib.ndiff(a, b) if x[:2] in ("- ", "+ ")]
    if not changed:
        print(f"AGREE ({len(a)} lines)")
        return 0
    for x in changed:
        print(("< " if x[0] == "-" else "> ") + x[2:])
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
