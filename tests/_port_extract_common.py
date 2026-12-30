"""Shared helpers for the Python ports of stage6, stage7 and stage8.

Python 3.13 stdlib only; every command is a subprocess argv list (no shell). Builds on
_port_base_common.Harness (per-run scratch dir under .raven, expect_failure family).
"""

from __future__ import annotations

import importlib.util
import os
import shutil
import subprocess
import sys
from pathlib import Path

from _port_base_common import (  # noqa: F401  (re-exported)
    CMD_TIMEOUT,
    ROOT,
    SKIP_MODEL_CHECK,
    Harness,
    TestFailure,
    base_env,
    eprint,
    main,
    raven,
    read_text,
)

ATTR = "-custom-attribute:raven_checked,raven_wrap"
RAVEN_IR = raven("raven-ir")
RAVEN_LEAN = raven("raven-lean")
RAVEN_QUINT = raven("raven-quint")


_lean_path_spec = importlib.util.spec_from_file_location("raven_lean_path", Path(__file__).resolve().with_name("_lean_path.py"))
_lean_path = importlib.util.module_from_spec(_lean_path_spec)
_lean_path_bytecode = sys.dont_write_bytecode
try:
    sys.dont_write_bytecode = True
    _lean_path_spec.loader.exec_module(_lean_path)
finally:
    sys.dont_write_bytecode = _lean_path_bytecode


def fail(message: str) -> None:
    raise TestFailure(message)


def say(message: str) -> None:
    print(message, flush=True)


def phases_from(env_name: str, default: str, argv: list[str] | None = None) -> set[str]:
    """Select known phases, preferring positional arguments over the environment."""
    if argv is None:
        argv = sys.argv[1:]
    if argv:
        selected = set(argv)
        source = "arguments"
    else:
        selected = set(os.environ.get(env_name, default).split(","))
        source = env_name
    invalid = selected - set(default.split(","))
    if invalid:
        names = ", ".join(repr(name) for name in sorted(invalid))
        fail(f"invalid phase selection in {source}: {names}; known phases: {default}")
    return selected


def replace_once(src: str | Path, dst: str | Path, old: str, new: str, what: str = "mutation") -> None:
    """Write dst = src with literal `old` replaced by `new`; old must occur exactly once."""
    text = Path(src).read_bytes().decode("utf-8", errors="replace")
    count = text.count(old)
    if count != 1:
        eprint(f"replace_once: expected exactly one occurrence of {old!r} in {src}, found {count}")
        fail(f"{what} did not apply")
    Path(dst).write_bytes(text.replace(old, new, 1).encode("utf-8"))


def same_bytes(a: str | Path, b: str | Path) -> bool:
    return Path(a).read_bytes() == Path(b).read_bytes()


def run_capture(h: Harness, argv: list[str], out: str | Path, env: dict[str, str] | None = None) -> None:
    """argv > out (stdout only, stderr inherited); non-zero exit fails (set -e)."""
    with open(out, "wb") as fh:
        h.run(argv, env=env, stdout=fh)


def run_both_to(h: Harness, argv: list[str], log: str | Path, env: dict[str, str] | None = None) -> int:
    return h.run_to_log(argv, env=env, log=str(log))


def finished_and_leaks(h: Harness, log: str) -> None:
    """grep 'Finished N tests' (printed) and fail on leaks, like the odin test blocks."""
    import re

    text = read_text(log)
    for line in text.splitlines():
        if re.search(r"Finished [0-9]+ tests", line):
            print(line, flush=True)
    if re.search(r"leak|bad free", text):
        fail("unit tests reported leaks")


def odin_unit_tests(h: Harness) -> None:
    log = h.path("unit.log")
    code = run_both_to(h, ["odin", "test", "ir", ATTR, f"-out:{h.path('ir_test')}"], log)
    if code != 0:
        eprint(read_text(log))
        fail("odin test ir failed")
    finished_and_leaks(h, log)


def ensure_lean_on_path() -> None:
    """Expose mise's pinned Lean and Lake without adding its compiler tools to PATH."""
    try:
        res = subprocess.run(
            ["mise", "where", "github:leanprover/lean4"], capture_output=True, text=True, timeout=60
        )
    except (OSError, subprocess.TimeoutExpired):
        return
    root = res.stdout.strip()
    if res.returncode != 0 or not root:
        return
    _lean_path.pin_lean_path(os.environ, root, ROOT)


def copytree(src: str | Path, dst: str | Path) -> None:
    shutil.copytree(src, dst, symlinks=True)


def count_lines_matching(path: str | Path, pred) -> int:
    return sum(1 for line in read_text(path).splitlines() if pred(line))


def file_contains(path: str | Path, needle: str) -> bool:
    return needle in read_text(path)
