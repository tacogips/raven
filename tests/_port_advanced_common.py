"""Shared helpers for the Python ports of adv_stage10..adv_stage14.

Python 3.13 stdlib only; every command is a subprocess argv list (no shell).
Builds on _port_extract_common / _port_base_common (Harness = per-run scratch dir under .raven).

Environment:
  ADV_UPDATE=1        rewrite the golden IR snapshots (as the .sh originals)
  ADV_PHASES=a,b,...  run only the named phases (default: all; names are listed per stage)
"""

from __future__ import annotations

import difflib
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

from _port_base_common import sed_first
from _port_extract_common import (  # noqa: F401  (re-exported)
    ATTR,
    CMD_TIMEOUT,
    ROOT,
    Harness,
    TestFailure,
    base_env,
    eprint,
    raven,
    read_text,
    say,
)

ADV = "--fragment=advanced"
COLL = ["-collection:raven=tests/parity_native", "-collection:advc=tests/adv_corpus"]
PKG = "tests/parity_native/packages"
PARITY_DIR = "tests/parity_native"


def fail(message: str) -> None:
    """The originals' fail(): `FAIL: msg` on stderr, exit 1."""
    raise TestFailure(message)


def run_main(fn, name: str) -> None:
    try:
        fn()
    except TestFailure as exc:
        eprint(f"FAIL: {exc}")
        sys.exit(exc.code)
    print(name, flush=True)


def phases(all_names: list[str]) -> set[str]:
    raw = ",".join(sys.argv[1:]) or os.environ.get("ADV_PHASES")  # argv wins over the env var
    if not raw:
        return set(all_names)
    chosen = {p for p in raw.split(",") if p}
    unknown = chosen - set(all_names)
    if unknown:
        fail(f"unknown ADV_PHASES entries {sorted(unknown)}; known: {all_names}")
    return chosen


# -- text helpers ------------------------------------------------------------
def count_lines(path: str | Path, pattern: str) -> int:
    """grep -c -E pattern file."""
    rx = re.compile(pattern)
    return sum(1 for line in read_text(path).splitlines() if rx.search(line))


def grep(path: str | Path, pattern: str) -> bool:
    return count_lines(path, pattern) > 0


def has_line(path: str | Path, exact: str) -> bool:
    """grep -qx exact file."""
    return exact in read_text(path).splitlines()


def newlines(path: str | Path) -> int:
    """wc -l."""
    return Path(path).read_bytes().count(b"\n")


def same_bytes(a: str | Path, b: str | Path) -> bool:
    return Path(a).read_bytes() == Path(b).read_bytes()


def text_diff(a: str | Path, b: str | Path, limit: int | None = None) -> str:
    """Unified diff text of a vs b ('' when equal)."""
    la = read_text(a).splitlines(keepends=True)
    lb = read_text(b).splitlines(keepends=True)
    lines = list(difflib.unified_diff(la, lb, str(a), str(b)))
    if limit is not None:
        lines = lines[:limit]
    return "".join(lines)


def sed_write(src: str | Path, dst: str | Path, old: str, new: str) -> bool:
    """dst = sed 's/old/new/' src (first literal match per line); True if it changed anything."""
    text = Path(src).read_bytes().decode("utf-8", errors="replace")
    out = sed_first(text, old, new)
    Path(dst).write_bytes(out.encode("utf-8"))
    return out != text


def sed_write_re(src: str | Path, dst: str | Path, pattern: str, new: str) -> bool:
    text = Path(src).read_bytes().decode("utf-8", errors="replace")
    rx = re.compile(pattern)
    out = "".join(rx.sub(new, line, count=1) for line in text.splitlines(keepends=True))
    Path(dst).write_bytes(out.encode("utf-8"))
    return out != text


def sed_delete_write(src: str | Path, dst: str | Path, patterns: list[str]) -> bool:
    """sed -e '/p1/d' -e '/p2/d' ...: drop every line matching any regex."""
    text = Path(src).read_bytes().decode("utf-8", errors="replace")
    rxs = [re.compile(p) for p in patterns]
    out = "".join(
        line for line in text.splitlines(keepends=True) if not any(rx.search(line) for rx in rxs)
    )
    Path(dst).write_bytes(out.encode("utf-8"))
    return out != text


_DIAG = re.compile(r"^.*:([0-9]+):([0-9]+): error\[([A-Z_]+)\].*$")


def diagnostics(err_text: str) -> list[str]:
    """grep -E ': error\\[' | sed -E 's#^.*:(L):(C): error\\[(CODE)\\].*$#CODE L:C#' (non-matching lines stay)."""
    out = []
    for line in err_text.splitlines():
        if re.search(r": error\[", line):
            out.append(_DIAG.sub(r"\3 \1:\2", line))
    return out


# -- process helpers ---------------------------------------------------------
def status(argv: list[str], stdout: str | Path | None = None, stderr: str | Path | None = None,
           env: dict[str, str] | None = None, merge: bool = False) -> int:
    """Run and return the exit status. stdout/stderr: a path to write, or None to inherit.
    merge=True is `> stdout 2>&1`. Signals map to 128+n like a shell."""
    opened = []
    try:
        so = se = None
        if stdout is not None:
            so = open(stdout, "wb")
            opened.append(so)
        if merge:
            se = subprocess.STDOUT
        elif stderr is not None:
            se = open(stderr, "wb")
            opened.append(se)
        try:
            rc = subprocess.run(argv, env=base_env(env), stdout=so, stderr=se, timeout=CMD_TIMEOUT).returncode
        except subprocess.TimeoutExpired:
            raise TestFailure(f"command timed out after {CMD_TIMEOUT}s: {' '.join(argv)}") from None
    finally:
        for fh in opened:
            fh.close()
    return 128 - rc if rc < 0 else rc


def quiet(argv: list[str]) -> int:
    return subprocess.run(
        argv, env=base_env(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=CMD_TIMEOUT
    ).returncode


def must(argv: list[str], stdout: str | Path | None = None, stderr: str | Path | None = None,
         env: dict[str, str] | None = None) -> None:
    """`set -e` command: non-zero exit fails the test."""
    rc = status(argv, stdout=stdout, stderr=stderr, env=env)
    if rc != 0:
        raise TestFailure(f"command failed ({rc}): {' '.join(argv)}", rc)


def python_ref(*args: str, stdout: str | Path) -> None:
    """python3 -I tests/parity_native/reference.py ARGS > stdout (set -e)."""
    must([sys.executable, "-I", f"{PARITY_DIR}/reference.py", *args], stdout=stdout)


# -- the shared stage skeleton ----------------------------------------------
class Adv:
    def __init__(self, h: Harness) -> None:
        self.h = h
        self.d = Path(h.dir).resolve(strict=True)
        self._ir: str | None = None

    # `odin build ir/cmd -out:.raven/raven-ir -o:minimal ATTR`, per run instead of a shared path
    def ir(self) -> str:
        if self._ir is None:
            out = self.h.path("raven-ir")
            must(["odin", "build", "ir/cmd", f"-out:{out}", "-o:minimal", ATTR])
            self._ir = out
        return self._ir

    def p(self, name: str) -> str:
        return str(self.d / name)

    def unit_tests(self, out_name: str, runtime_checks: bool) -> None:
        if not Path("ir/adv_tests").is_dir():
            fail("ir/adv_tests does not exist in this checkout (the advanced IR tests live in the main copy)")
        log = self.p("unit.log")
        output = Path(self.p("adv14")).resolve()
        output.mkdir(exist_ok=True)
        argv = ["odin", "test", "ir/adv_tests", *COLL, ATTR, f"-define:RAVEN_PARITY_OUT={output}/"]
        if runtime_checks:
            argv.append("-define:RAVEN_RUNTIME_CHECKS=true")
        argv.append(f"-out:{self.p(out_name)}")
        if status(argv, stdout=log, merge=True) != 0:
            sys.stderr.write(read_text(log))
            sys.stderr.flush()
            raise TestFailure("odin test ir/adv_tests failed")
        text = read_text(log)
        finished = [ln for ln in text.splitlines() if re.search(r"Finished [0-9]+ tests", ln)]
        if not finished:  # `grep -E 'Finished ...'` under set -e
            sys.stderr.write(text)
            raise TestFailure("no 'Finished N tests' line in the unit test log")
        for ln in finished:
            print(ln, flush=True)
        if re.search(r"leak|bad free", text):
            fail("unit tests reported leaks")

    def odin_check(self, pkg: str) -> None:
        if status(["odin", "check", pkg, "-no-entry-point", *COLL, ATTR]) != 0:
            fail(f"{pkg}: odin check")

    def cli_check(self, valid: list[str], final_cli: str) -> None:
        """real odin check, then the advanced fragment; finally one multi-package check via final_cli."""
        ir = self.ir()
        for p in valid:
            self.odin_check(p)
            if status([ir, "check", ADV, p], stdout=os.devnull) != 0:
                fail(f"{p}: rejected by the advanced fragment")
        must([final_cli, "check", ADV, *valid], stdout=os.devnull)

    def core_rejects(self, pkgs: list[str], pattern: str | None, forbid: str | None = None,
                     what: str = "unexpected core diagnostics") -> None:
        ir, err = self.ir(), self.p("err")
        for p in pkgs:
            if status([ir, "check", p], stdout=os.devnull, stderr=err) == 0:
                fail(f"{p}: accepted by the core fragment")
            if pattern is not None and not grep(err, pattern):
                sys.stderr.write(read_text(err))
                fail(f"{p}: {what}")
            if forbid is not None and grep(err, forbid):
                fail(f"{p}: stage codes leaked into the core fragment")

    def golden(self, valid: list[str], golden: str) -> None:
        ir = self.ir()
        Path(golden).mkdir(parents=True, exist_ok=True)
        count = 0
        for p in valid:
            name = os.path.basename(p)
            a, b = self.p(f"{name}.json"), self.p(f"{name}.again.json")
            must([ir, "dump", ADV, p], stdout=a)
            must([ir, "dump", ADV, p], stdout=b)
            if not same_bytes(a, b):
                fail(f"{name}: JSON is not deterministic")
            g = f"{golden}/{name}.json"
            if os.environ.get("ADV_UPDATE") == "1":
                shutil.copyfile(a, g)
            if not Path(g).is_file():
                fail(f"missing golden {g} (run with ADV_UPDATE=1)")
            if not same_bytes(a, g):
                sys.stderr.write(text_diff(g, a, 30))
                fail(f"{name}: IR differs from the golden snapshot")
            count += 1
        say(f"{count} snapshots identical")

    def negative_corpus(self, files: list[str], min_files: int, min_diags: int, empty_msg: bool,
                        header: str | None = None) -> None:
        ir, out, err = self.ir(), self.p("out"), self.p("err")
        checked = diagnostics_n = 0
        for f in files:
            expected = sorted(
                line[len("// expect: "):]
                for line in read_text(f).splitlines()
                if line.startswith("// expect: ")
            )
            if not expected:
                fail(f"{f} has no expectations")
            want_odin = "fails" if any(ln.startswith("// odin-check: fails") for ln in read_text(f).splitlines()) else "ok"
            have_odin = "ok" if quiet(["odin", "check", f, "-file", "-no-entry-point", *COLL, ATTR]) == 0 else "fails"
            if have_odin != want_odin:
                fail(f"{f}: the real Odin compiler says '{have_odin}', header says '{want_odin}'")
            if status([ir, "check", ADV, f], stdout=out, stderr=err) == 0:
                fail(f"{f}: accepted")
            got = sorted(diagnostics(read_text(err)))
            if got != expected:
                eprint("--- expected")
                eprint("\n".join(expected))
                eprint("--- got")
                eprint("\n".join(got))
                sys.stderr.write(read_text(err))
                fail(f"{f}: diagnostics differ")
            if empty_msg and grep(err, r": error\[[A-Z_]+\]: *$"):
                fail(f"{f}: empty diagnostic message")
            checked += 1
            diagnostics_n += len(expected)
        say(f"{checked} invalid files rejected with {diagnostics_n} exact diagnostics")
        if not (checked >= min_files and diagnostics_n >= min_diags):
            fail("negative corpus is too small")

    def must_reject(self, argv_pkg: str, pattern: str, what: str, accepted_msg: str) -> None:
        """`if IR check ADV pkg 2>err >/dev/null; then fail; fi; grep -E pattern err || {cat; fail}`."""
        err = self.p("err")
        if status([self.ir(), "check", ADV, argv_pkg], stdout=os.devnull, stderr=err) == 0:
            fail(accepted_msg)
        if not grep(err, pattern):
            sys.stderr.write(read_text(err))
            fail(what)

    def dump(self, pkg: str, out: str) -> None:
        must([self.ir(), "dump", ADV, pkg], stdout=out)

    def native_check(self) -> None:
        log = self.p("check.log")
        if status([sys.executable, f"{PARITY_DIR}/check.py"], stdout=log, merge=True) != 0:
            sys.stderr.write(read_text(log))
            fail("tests/parity_native/check.py")
