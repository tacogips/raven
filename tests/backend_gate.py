"""Quint/Lean backends after the advanced frontend.

Run from the root: mise exec -- python tests/backend_gate.py

  1. Core models: extract-quint / extract-lean / quint-vectors / lean-vectors outputs are byte
     identical to the snapshots in tests/ir_corpus/backend_golden. BACKEND_UPDATE=1 with
     BACKEND_BASELINE=<dir of a core-only ir package> regenerates them from that independent
     baseline build, never from the current emitters.
  2. Advanced packages produce Lean definitions and vectors. Both freshness checks reject forgeries.
  3. The mixed construct fixture requires a Quint bound and compiles in Lean with a measure.
  4. A state-updating core module is identical under both fragments.
  5. `bounds` reports loops and recursion without an explicit bound.
  6. The native CLI (bin/raven-ir) passes the advanced options through.

Differences from the shell original, all deliberate:
  * Scratch files and the built binary live in a private mkdtemp dir under .raven/ (the original
    wrote the shared .raven/raven-ir), so concurrent runs do not collide.
  * The command under test is bin/raven-ir (native CLI). The original's build of ir/cmd is kept as a
    compile check; set BACKEND_IR=built to run the gate against that freshly built binary instead.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

from _port_extract_common import (
    ATTR,
    CMD_TIMEOUT,
    RAVEN_IR,
    Harness,
    base_env,
    eprint,
    fail,
    main,
    read_text,
    same_bytes,
    say,
)

ADV = "--fragment=advanced"
GOLDEN = Path("tests/ir_corpus/backend_golden")

CONSTRUCTS = """package constructs

import "raven:spec"

Row :: struct { cells: [4]u8, n: u8 }

@(raven_checked)
get :: proc(r: Row, i: u32) -> u8 { return r.cells[i] }

@(raven_checked)
sum :: proc(xs: []u8) -> u32 {
    acc: u32 = 0
    i: u32 = 0
    for i < u32(len(xs)) {
        spec.decreases(u32(len(xs)) - i)
        if xs[i] == 0 { i += 1; continue }
        if acc > 1000 { break }
        acc += u32(xs[i])
        i += 1
    }
    return acc
}

@(raven_checked)
put :: proc(r: ^Row, i: u32, v: u8) { r.cells[i] = v }

@(raven_checked)
view :: proc(r: Row) -> u32 {
    d := r.cells
    return sum(d[1:3]) + u32(len(d)) + u32(len([2]u8{1, 2}))
}

@(raven_checked)
fact :: proc(n: u32) -> u32 {
    spec.decreases(n)
    spec.bound(40)
    if n == 0 { return 1 }
    return fact(n - 1)
}

@(raven_checked)
fill :: proc(xs: []u8) { xs[0] = 1 }

@(raven_checked)
bump :: proc(r: ^Row) { c := &r.n; c^ += 1 }
"""


def ex(argv: list[str], out: str | Path | None = None, err: str | Path | None = None) -> int:
    """Run argv (no shell); stdout/stderr go to the given files or are discarded. Returns the exit code."""
    fo = open(out, "wb") if out else subprocess.DEVNULL
    fe = open(err, "wb") if err else subprocess.DEVNULL
    try:
        return subprocess.run(argv, env=base_env(), stdout=fo, stderr=fe, timeout=CMD_TIMEOUT).returncode
    except subprocess.TimeoutExpired:
        fail(f"command timed out after {CMD_TIMEOUT}s: {' '.join(argv)}")
        raise
    finally:
        if out:
            fo.close()
        if err:
            fe.close()


def grep(pattern: str, path: str | Path) -> bool:
    """grep -E (per line)."""
    return re.search(pattern, read_text(path), re.MULTILINE) is not None


def grep_f(needle: str, path: str | Path) -> bool:
    """grep -F."""
    return needle in read_text(path)


def has_line(text: str, line: str) -> bool:
    """grep -qx: a whole line equals `line`."""
    return line in text.splitlines()


def gname(src: str | Path) -> str:
    n = Path(src).name
    return n[:-5] if n.endswith(".odin") else n


def run_all(binary: str, src: str, out: Path) -> None:
    """The four backend commands, outputs in out/<name>.<ext>, exit codes recorded in <file>.rc."""
    n = gname(src)
    cmds = [
        ("qnt", ["extract-quint", src, "-o", str(out / f"{n}.qnt")]),
        ("lean", ["extract-lean", src, "-o", str(out / f"{n}.lean")]),
        ("vec.qnt", ["quint-vectors", "--seed", "7", "--count", "12", src, "-o", str(out / f"{n}.vec.qnt")]),
        ("vec.lean", ["lean-vectors", "--seed", "7", "--count", "12", src, "-o", str(out / f"{n}.vec.lean")]),
    ]
    for ext, args in cmds:
        rc = ex([binary, *args])
        (out / f"{n}.{ext}.rc").write_text(f"{rc}\n")


def core_sources() -> list[str]:
    return ["examples/gate_controller", *sorted(str(p) for p in Path("tests/ir_corpus/valid").glob("*"))]


def gate() -> None:
    Path(".raven").mkdir(exist_ok=True)
    with Harness("backend") as h:
        d = Path(h.dir)
        say("== build ==")
        built = d / "raven-ir"
        log = d / "build.log"
        berr = d / "build.err"
        rc = ex(["odin", "build", "ir/cmd", f"-out:{built}", "-o:minimal", ATTR], out=log, err=berr)
        if rc != 0:
            eprint(read_text(log))
            eprint(read_text(berr))
            fail("odin build ir/cmd failed")
        ir = str(built) if os.environ.get("BACKEND_IR") == "built" else RAVEN_IR

        def irx(args: list[str], out=None, err=None) -> int:
            return ex([ir, *args], out=out, err=err)

        if os.environ.get("BACKEND_UPDATE") == "1":
            baseline = os.environ.get("BACKEND_BASELINE", "")
            if not baseline:
                fail("BACKEND_UPDATE=1 needs BACKEND_BASELINE=<core-only ir package dir>")
            # the baseline's own tests import relative example paths, so build only its sources
            (d / "base" / "cmd").mkdir(parents=True)
            for f in sorted(Path(baseline).glob("*.odin")):
                if not f.name.endswith("_test.odin"):
                    shutil.copy(f, d / "base" / f.name)
            shutil.copy(Path(baseline) / "cmd" / "main.odin", d / "base" / "cmd")
            base_bin = d / "baseline-ir"
            if ex(["odin", "build", str(d / "base" / "cmd"), f"-out:{base_bin}", "-o:minimal", ATTR]) != 0:
                fail("baseline build failed")
            shutil.rmtree(GOLDEN, ignore_errors=True)
            GOLDEN.mkdir(parents=True)
            for src in core_sources():
                run_all(str(base_bin), src, GOLDEN)
            say(f"golden files rewritten from the baseline build {baseline}")

        # -- 1 ----------------------------------------------------------------------------------
        say("== core models: identical to the core-only baseline ==")
        core = d / "core"
        core.mkdir()
        count = 0
        # BACKEND_SKIP_CORE=1 skips only this phase (for trees without the baseline snapshots)
        skip_core = os.environ.get("BACKEND_SKIP_CORE") == "1" or "--skip-core" in sys.argv[1:]
        if skip_core:
            say("(BACKEND_SKIP_CORE=1: golden comparison skipped)")
        for src in [] if skip_core else core_sources():
            run_all(ir, src, core)
            n = gname(src)
            for ext in ("qnt", "lean", "vec.qnt", "vec.lean"):
                g_rc = GOLDEN / f"{n}.{ext}.rc"
                if not g_rc.is_file() or not same_bytes(core / f"{n}.{ext}.rc", g_rc):
                    fail(f"{src}: exit status of {ext} differs from the baseline")
                if read_text(g_rc).strip() == "0":
                    gold = GOLDEN / f"{n}.{ext}"
                    cur = core / f"{n}.{ext}"
                    if not gold.is_file() or not cur.is_file() or not same_bytes(cur, gold):
                        if gold.is_file() and cur.is_file():
                            import difflib

                            diff = difflib.unified_diff(
                                read_text(gold).splitlines(), read_text(cur).splitlines(), lineterm=""
                            )
                            eprint("\n".join(list(diff)[:20]))
                        fail(f"{src}: {ext} output differs from the baseline")
                    count += 1
        if not skip_core:
            if count != 4 * len(core_sources()):
                fail(f"only {count} baseline outputs compared")
            say(f"{count} outputs byte-identical to the baseline")

        # -- 2 ----------------------------------------------------------------------------------
        say("== advanced Lean definitions, vectors and freshness checks ==")
        adv = sorted(str(p) for p in Path("tests/parity_native/packages").glob("*")) + sorted(
            str(p) for p in Path("tests").glob("adv_corpus/stage*/valid/*")
        )
        o = d / "o"
        errf = d / "err"
        forged = d / "forged"
        if len(adv) < 14:
            fail("incomplete advanced corpus")
        for src in adv:
            for c in ("extract-lean", "lean-vectors"):
                o.unlink(missing_ok=True)
                if irx([c, ADV, src, "-o", str(o)], err=errf) != 0 or not o.is_file() or not o.stat().st_size:
                    eprint(read_text(errf))
                    fail(f"{src}: {c} did not produce Lean")
                if c == "extract-lean" and irx(["check-lean", ADV, src, str(o)]) != 0:
                    fail(f"{src}: fresh extraction refused")
            # check-quint / check-lean must not bless a hand-written file either
            forged.write_text("// forged\n")
            if irx(["check-quint", ADV, src, str(forged)]) == 0:
                fail(f"{src}: check-quint accepted")
            if irx(["check-lean", ADV, src, str(forged)]) == 0:
                fail(f"{src}: check-lean accepted")
        say(f"{len(adv)} advanced packages checked")

        # -- 3 ----------------------------------------------------------------------------------
        say("== combined constructs, recursion, bounds and measures ==")
        cdir = Path(h.dir).resolve(strict=True) / "c"
        cdir.mkdir()
        (cdir / "constructs.odin").write_text(CONSTRUCTS)
        odin_err = d / "odin.err"
        if ex(["odin", "check", str(cdir), "-no-entry-point", "-collection:raven=tests/parity_native", ATTR], err=odin_err) != 0:
            eprint(read_text(odin_err))
            fail("construct sample is not valid Odin")
        if irx(["extract-quint", ADV, str(cdir)], err=errf) == 0:
            fail("construct sample without a loop bound accepted by Quint")
        if not grep_f("E_QUINT_REQUIRES_BOUND", errf):
            eprint(read_text(errf))
            fail("Quint: the unbounded loop is not reported as E_QUINT_REQUIRES_BOUND")
        if grep_f("not supported by the Quint backend", errf):
            eprint(read_text(errf))
            fail("Quint still refuses a construct it translates")
        sample = d / "Constructs.lean"
        if irx(["extract-lean", ADV, str(cdir), "-o", str(sample)], err=errf) != 0:
            eprint(read_text(errf))
            fail("Lean rejected the mixed construct fixture")
        from _port_extract_common import ensure_lean_on_path
        ensure_lean_on_path()
        if ex(["lean", "-DwarningAsError=true", str(sample)], out=o, err=errf) != 0:
            eprint(read_text(o) + read_text(errf))
            fail("generated mixed construct fixture does not compile")
        say("constructs checked by Lean")

        # -- 4 ----------------------------------------------------------------------------------
        say("== a state-updating core module stays extractable under the advanced fragment ==")
        for src in (
            "examples/gate_controller",
            "tests/ir_corpus/valid/state_update.odin",
            "tests/ir_corpus/valid/structs.odin",
        ):
            a_q, c_q, a_l, c_l = (str(d / x) for x in ("a.qnt", "c.qnt", "a.lean", "c.lean"))
            if irx(["extract-quint", ADV, src, "-o", a_q]) != 0:
                fail(f"{src}: scalar module refused under --fragment=advanced")
            if irx(["extract-quint", src, "-o", c_q]) != 0:
                fail(f"{src}: core extract-quint failed")
            if not same_bytes(a_q, c_q):
                fail(f"{src}: Quint differs between fragments")
            if irx(["extract-lean", ADV, src, "-o", a_l]) != 0:
                fail(f"{src}: scalar module refused under --fragment=advanced (Lean)")
            if irx(["extract-lean", src, "-o", c_l]) != 0:
                fail(f"{src}: core extract-lean failed")
            if not same_bytes(a_l, c_l):
                fail(f"{src}: Lean differs between fragments")
        say("identical under both fragments")

        # -- 5 ----------------------------------------------------------------------------------
        say("== bounds command ==")
        b6 = d / "b6.txt"
        if irx(["bounds", ADV, "tests/parity_native/packages/06_recursion_unbounded"], out=b6) != 0:
            fail("bounds: package 06 failed")
        if not grep(r"unbounded recursive procedure in gcd_unbounded", b6):
            eprint(read_text(b6))
            fail("bounds: missing the unbounded recursion of package 06")
        if not has_line(read_text(b6), "1 unbounded"):
            eprint(read_text(b6))
            fail("bounds: package 06 count")

        def bounds_zero(args: list[str], msg: str) -> None:
            out = d / "bz.txt"
            if irx(["bounds", *args], out=out) != 0 or not has_line(read_text(out), "0 unbounded"):
                fail(msg)

        bounds_zero([ADV, "tests/parity_native/packages/05_recursion_bounded"], "bounds: package 05 is bounded")
        bounds_zero([ADV, "tests/parity_native/packages/03_loop_static_range"], "bounds: static range loops need no bound")
        bounds_zero(["examples/gate_controller"], "bounds: core module")
        status = irx(["bounds"])
        if status != 2:
            fail(f"bounds without a path should exit 2, got {status}")
        status = irx(["bounds", "--fragment=bogus", "x"])
        if status != 2:
            fail(f"unknown fragment should exit 2, got {status}")
        say("bounds ok")

        # -- 6 ----------------------------------------------------------------------------------
        say("== native bin/raven-ir passes the advanced options through ==")
        if irx(["check", ADV, "tests/parity_native/packages/01_fixed_arrays"]) != 0:
            fail("raven-ir check --fragment=advanced")
        w = d / "w.txt"
        if irx(["bounds", ADV, "tests/parity_native/packages/06_recursion_unbounded"], out=w) != 0 or not has_line(
            read_text(w), "1 unbounded"
        ):
            fail("raven-ir bounds")
        if irx(["extract-quint", ADV, "tests/parity_native/packages/01_fixed_arrays"]) != 0:
            fail("raven-ir extract-quint refused arrays")
        if irx(["extract-lean", ADV, "tests/parity_native/packages/01_fixed_arrays"]) != 0:
            fail("raven-ir extract-lean refused arrays")

        say("backend gate ok")


if __name__ == "__main__":
    main(gate, "backend_gate")
