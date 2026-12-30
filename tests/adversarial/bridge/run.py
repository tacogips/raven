#!/usr/bin/env python3
"""Adversarial regression suite for the Lean proof gate, the Lean ABI bindings,
the multi-module runtime and the Quint x Lean x Odin contract runner.
The tools.py checks each text and trace mutation.
See impl-plans/fable-bridge.md for the findings.

    mise exec -- python tests/adversarial/bridge/run.py

Deterministic, runs from any directory, writes only under a fresh
.raven/fable_bridge_py_XXXXXX directory (run.log is the result log,
commands.log has the full output of every command). Production sources are
never modified; mutants are built from copies in that directory.

Result lines:
  PASS    <id>  a control or a property that holds
  DEFECT  <id>  a real defect is still present (the suite then exits 1)
  BROKEN  <id>  the harness could not make its measurement: a positive
                control failed or a step failed for an unexpected cause
                (exit 2, never reported as a defect)
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import importlib.util as _scratch_import
_scratch_spec = _scratch_import.spec_from_file_location("raven_scratch", __import__("pathlib").Path(__file__).resolve().parents[2] / "scratch.py")
_scratch_module = _scratch_import.module_from_spec(_scratch_spec)
_scratch_sys = __import__("sys")
_scratch_bytecode = _scratch_sys.dont_write_bytecode
try:
    _scratch_sys.dont_write_bytecode = True
    _scratch_spec.loader.exec_module(_scratch_module)
finally:
    _scratch_sys.dont_write_bytecode = _scratch_bytecode
Scratch = _scratch_module.Scratch
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]

_lean_path_spec = _scratch_import.spec_from_file_location("raven_lean_path", ROOT / "tests" / "_lean_path.py")
_lean_path = _scratch_import.module_from_spec(_lean_path_spec)
_lean_path_bytecode = sys.dont_write_bytecode
try:
    sys.dont_write_bytecode = True
    _lean_path_spec.loader.exec_module(_lean_path)
finally:
    sys.dont_write_bytecode = _lean_path_bytecode

os.chdir(ROOT)
HERE = "tests/adversarial/bridge"
FX = HERE + "/fixtures"
(ROOT / ".raven").mkdir(exist_ok=True)

# The same Lean that bin/raven-lean uses, for the "plain lean accepts it" preconditions.
try:
    _w = subprocess.run(["mise", "where", "github:leanprover/lean4"], capture_output=True, text=True)
except OSError:
    pass
else:
    if _w.returncode == 0:
        _lean_path.pin_lean_path(os.environ, _w.stdout.strip(), ROOT)
# the native raven CLI (bin/raven-lean ...) must be reachable as argv[0] paths below
RAVEN_LEAN = "bin/raven-lean"
# Harness guard: a hung command becomes status 124 instead of blocking forever.
CMD_TIMEOUT = int(os.environ.get("RAVEN_BRIDGE_CMD_TIMEOUT", "900"))

# raven-lean only accepts module paths made of letters, digits, _ and /.
TMP = str((_scratch := Scratch(ROOT / ".raven", "fable_bridge_py_")).path)
TMP = os.path.relpath(TMP, ROOT)
LOG = TMP + "/run.log"
for d in ("logs", "lean", "traces"):
    os.makedirs(f"{TMP}/{d}")
PASS_IDS: list[str] = []
DEFECT_IDS: list[str] = []
BROKEN_IDS: list[str] = []
open(f"{TMP}/commands.log", "w").close()
_logf = open(LOG, "w", encoding="utf-8")


def emit(text: str = "") -> None:
    print(text, flush=True)
    _logf.write(text + "\n")
    _logf.flush()


def pass_(i: str, msg: str) -> None:
    emit(f"PASS    {i}: {msg}")
    PASS_IDS.append(i)


def defect(i: str, msg: str) -> None:
    emit(f"DEFECT  {i}: {msg}")
    DEFECT_IDS.append(i)


def broken(i: str, msg: str) -> None:
    emit(f"BROKEN  {i}: {msg}")
    BROKEN_IDS.append(i)


def section(*words: str) -> None:
    emit()
    emit("== " + " ".join(words) + " ==")


def indent(text: str) -> None:
    for line in text.splitlines():
        emit("        | " + line)


def head(text: str, n: int) -> str:
    return "\n".join(text.splitlines()[:n])


def tail(text: str, n: int) -> str:
    lines = text.splitlines()
    return "\n".join(lines[-n:] if n else [])


def one_line(text: str) -> str:
    return text.replace("\n", " ")


def semis(text: str) -> str:
    return text.replace("\n", ";")


def grep_first(pattern: str, text: str, flags: int = 0) -> str | None:
    m = re.search(pattern, text, flags | re.MULTILINE)
    if not m:
        return None
    for line in text.splitlines():
        if re.search(pattern, line, flags):
            return line
    return m.group(0)


def has(pattern: str, text: str) -> bool:
    return re.search(pattern, text, re.MULTILINE) is not None


def has_line(line: str, text: str) -> bool:
    return line in text.splitlines()


class Run:
    status = 0
    log = ""
    path = ""


R = Run()


def run(name: str, argv: list[str], env: dict[str, str] | None = None) -> None:
    """Sets R.status and R.log; the full output goes to commands.log."""
    R.path = f"{TMP}/logs/{name}.log"
    full_env = None
    if env is not None:
        full_env = dict(os.environ)
        full_env.update(env)
    try:
        p = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=full_env,
                           timeout=CMD_TIMEOUT)
        out = p.stdout.decode("utf-8", errors="replace")
        R.status = p.returncode
    except subprocess.TimeoutExpired as e:
        out = (e.stdout or b"").decode("utf-8", errors="replace") + f"\nharness: timed out after {CMD_TIMEOUT}s\n"
        R.status = 124
    except OSError as e:
        out = f"{e}\n"
        R.status = 127
    R.log = out
    Path(R.path).write_text(out, encoding="utf-8")
    with open(f"{TMP}/commands.log", "a", encoding="utf-8") as f:
        f.write(f"--- [{name}] exit={R.status}: {' '.join(argv)}\n")
        for line in out.splitlines():
            f.write("    | " + line + "\n")


def cause() -> str:
    m = grep_first(r"audit|Lean ABI|error", R.log)
    if m is not None:
        return m
    return R.log.splitlines()[0] if R.log.splitlines() else ""


def edit(mode: str, *args: str) -> bool:
    return subprocess.run([sys.executable, "-I", f"{HERE}/tools.py", mode, *args]).returncode == 0


# --- command helpers -----------------------------------------------------------------
def lean_env(out: str, lib: str, package: str, bindings: str, binp: str) -> dict[str, str]:
    return {
        "RAVEN_LEAN_OUT": out,
        "RAVEN_LEAN_LIB": lib,
        "RAVEN_LEAN_PACKAGE": package,
        "RAVEN_LEAN_BINDINGS": bindings,
        "RAVEN_LEAN_BIN": binp,
    }


def odin_link(name: str, out: str, package: str, libdir: str, flags: list[str] | None = None) -> None:
    run(
        name,
        ["odin", "build", package, f"-out:{out}", *(flags or []),
         f'-extra-linker-flags:-L"{ROOT}/{libdir}" -Wl,-rpath,"{ROOT}/{libdir}"'],
    )


# --- proof gate ----------------------------------------------------------------------
def compiles(i: str, file: str) -> bool:
    run(f"lean.{i}", ["lean", "-DwarningAsError=true", file])
    if R.status != 0:
        broken(i, f"fixture {file} is not accepted by plain 'lean -DwarningAsError=true'")
        indent(head(R.log, 5))
        return False
    return True


def gate_accepts(i: str, file: str) -> None:
    run(f"prove.{i}", [RAVEN_LEAN, "prove", file])
    if R.status == 0 and has(r"^axiom audit ok", R.log):
        pass_(i, f"control: {grep_first(r'^axiom audit ok', R.log)}")
    else:
        broken(i, f"control {file} was not accepted (status {R.status})")
        indent(head(R.log, 5))


def gate_rejects(i: str, file: str, pattern: str) -> None:
    run(f"prove.{i}", [RAVEN_LEAN, "prove", file])
    if R.status != 0 and has(pattern, R.log):
        pass_(i, f"control: rejected, {grep_first(pattern, R.log).lstrip(' ')}")
    else:
        broken(i, f"control {file} expected a rejection matching /{pattern}/ (status {R.status})")
        indent(head(R.log, 5))


def gate_attack(i: str, file: str, why: str) -> None:
    if not compiles(i, file):
        return
    run(f"prove.{i}", [RAVEN_LEAN, "prove", file])
    if R.status != 0:
        pass_(i, f"rejected: {cause()}")
    else:
        defect(i, why)
        emit(f"        repro:    bin/raven-lean prove {file}")
        emit("        expected: non-zero exit")
        last = R.log.splitlines()[-1] if R.log.splitlines() else ""
        emit(f"        observed: exit 0, {last}")


def section_gate() -> None:
    section("A. raven-lean prove: the axiom audit on unsound proofs the compiler accepts")
    L = f"{TMP}/lean"
    gate_accepts("A0a", f"{FX}/Clean.lean")
    gate_rejects("A0b", "tests/lean_negative/CustomAxiom.lean", "is a custom axiom")
    gate_rejects("A0c", "tests/lean_negative/Reduce.lean", "depends on .*native_decide")
    if compiles("A0d", "tests/lean_negative/UnsafeExport.lean"):
        gate_rejects("A0d", "tests/lean_negative/UnsafeExport.lean", "evil is unsafe")
    src = "tests/lean_negative/imported"
    run("helper", ["lean", f"--root={src}", "-o", f"{L}/Helper.olean", f"{src}/Helper.lean"])
    if R.status:
        broken("A0e", "could not compile the implementation replacement fixture")
    else:
        env = {"LEAN_PATH": str(Path(L).resolve())}
        run("plain_import", ["lean", "-DwarningAsError=true", f"{src}/Main.lean"], env)
        if R.status:
            broken("A0e", "plain Lean could not import the precompiled helper")
        else:
            run("prove.A0e", [RAVEN_LEAN, "prove", f"{src}/Main.lean"], env)
            if R.status == 1 and "spec_fn is marked @[implemented_by evil]" in R.log:
                pass_("A0e", "audit rejects code replacement in a precompiled dependency")
            else:
                defect("A0e", f"missing dependency audit diagnostic ({R.status}): {R.log[-500:]}")

    # A1: the audit greps Lean's stdout for its summary; the audited file can print one first.
    if edit("cut", f"{FX}/SpoofCount.lean", f"{L}/SpoofCountControl.lean", "-- SPOOF"):
        gate_rejects("A1a", f"{L}/SpoofCountControl.lean", "declares no theorems")
    else:
        broken("A1a", "could not build the control twin")
    gate_attack(
        "A1", f"{FX}/SpoofCount.lean",
        'audit accepts a file with no theorem: it reads its summary back from stdout (first match) and the file prints "RAVEN_AUDIT ... theorems=1 ..." itself',
    )

    # A2: user namespace whose name starts with an underscore.
    if edit("subst", f"{FX}/InternalNs.lean", f"{L}/InternalNsA.lean", "namespace _trusted", "namespace Trusted") and edit("subst", 
        f"{L}/InternalNsA.lean", f"{L}/InternalNsControl.lean", "end _trusted", "end Trusted"
    ):
        gate_rejects("A2a", f"{L}/InternalNsControl.lean", "Trusted.trustMe is a custom axiom")
    else:
        broken("A2a", "could not build the control twin")
    gate_attack(
        "A2", f"{FX}/InternalNs.lean",
        'audit skips every declaration in a namespace whose name starts with "_" (Name.isInternal): a custom axiom and a false theorem inside it pass',
    )

    # A3: private theorem.
    if edit("subst", f"{FX}/PrivateNative.lean", f"{L}/PrivateNativeControl.lean", "private theorem", "theorem"):
        gate_rejects("A3a", f"{L}/PrivateNativeControl.lean", "hidden_fact.* (depends on|is a custom axiom)")
    else:
        broken("A3a", "could not build the control twin")
    gate_attack(
        "A3", f"{FX}/PrivateNative.lean",
        'audit skips private declarations (their _private.* names are "internal"): a private theorem proved by native_decide passes',
    )

    # A4: the audit code is elaborated inside the namespace the file leaves open.
    if edit("subst", f"{FX}/ShadowNs.lean", f"{L}/ShadowNsControl.lean", "def collectAxioms", "def collectAxiomsUnused"):
        gate_rejects("A4a", f"{L}/ShadowNsControl.lean", "shFact.* (depends on|is a custom axiom)")
    else:
        broken("A4a", "could not build the control twin")
    gate_attack(
        "A4", f"{FX}/ShadowNs.lean",
        "audit is elaborated in the namespace the audited file leaves open; a local collectAxioms shadows Lean.collectAxioms and hides native_decide",
    )

    # A5: declaration added without the kernel check.
    if edit("subst", f"{FX}/SkipKernel.lean", f"{L}/SkipKernelControl.lean", "set_option debug.skipKernelTC true in", ""):
        run("lean.A5a", ["lean", "-DwarningAsError=true", f"{L}/SkipKernelControl.lean"])
        if R.status != 0 and re.search(r"skFalse|kernel|type mismatch", R.log):
            pass_("A5a", "control: with the kernel check the same declaration is rejected by Lean")
        else:
            broken("A5a", f"kernel accepted the ill-typed declaration (status {R.status})")
    else:
        broken("A5a", "could not build the control twin")
    gate_attack(
        "A5", f"{FX}/SkipKernel.lean",
        "audit accepts a proof of False that was added with debug.skipKernelTC (never type-checked by the kernel, no axiom used); a false theorem about an export follows from it",
    )


# --- proven semantics vs executed semantics ------------------------------------------
def section_semantics() -> None:
    section("B. the code that runs is the code that was proved")
    i = "B1"
    file = f"{FX}/ImplBy.lean"
    if not compiles(i, file):
        return
    run(f"prove.{i}", [RAVEN_LEAN, "prove", file])
    if R.status != 0:
        pass_(i, f"gate rejects implemented_by: {cause()}")
        return
    os.makedirs(f"{TMP}/ib_pkg", exist_ok=True)
    shutil.copyfile(f"{HERE}/odin/ib/main.odin", f"{TMP}/ib_pkg/main.odin")
    env = lean_env(f"{TMP}/ib", "raven_ib", "main", f"{TMP}/ib_pkg/bindings.odin", f"{TMP}/ib/app")
    run(f"bind.{i}", [RAVEN_LEAN, "bindings", file], env)
    if R.status != 0:
        pass_(i, f"bindings gate rejects implemented_by: {cause()}")
        return
    run(f"build.{i}", [RAVEN_LEAN, "build", file, f"{TMP}/ib_pkg"], env)
    if R.status != 0:
        broken(i, "bindings were generated but the build failed")
        indent(tail(R.log, 5))
        return
    run(f"run.{i}", [f"{TMP}/ib/app"])
    if has_line("IB over=3 under=2", R.log):
        pass_(i, "native result agrees with the theorem")
    elif has_line("IB over=9 under=2", R.log):
        defect(
            i,
            "raven-lean prove/build accept @[implemented_by]: the exported native code violates the theorem that was audited (theorem clampApi_le: result <= limit)",
        )
        emit(f"        repro:    bin/raven-lean prove {file}; build and call raven_ib_clamp(9, 3)")
        emit("        expected: rejection, or 3 (the proved definition)")
        emit("        observed: prove exit 0, build exit 0, raven_ib_clamp(9, 3) = 9")
    else:
        broken(i, f"unexpected program output: {one_line(head(R.log, 2))} ")


# --- ABI -----------------------------------------------------------------------------
def section_abi() -> None:
    section("C. bindings: the Lean-side signature source")
    os.makedirs(f"{TMP}/se", exist_ok=True)
    os.makedirs(f"{TMP}/se_ctl", exist_ok=True)
    sig = r"^raven_se_neg :: proc\(a0: i32\) -> i32 \{$"
    if edit("cut", f"{FX}/SpoofExports.lean", f"{TMP}/lean/SpoofExportsControl.lean", "-- SPOOF"):
        env = lean_env(f"{TMP}/se_ctl", "raven_se", "main", f"{TMP}/se_ctl/bindings.odin", f"{TMP}/se_ctl/app")
        run("bind.C1a", [RAVEN_LEAN, "bindings", f"{TMP}/lean/SpoofExportsControl.lean"], env)
        bpath = Path(f"{TMP}/se_ctl/bindings.odin")
        if R.status == 0 and bpath.exists() and has(sig, bpath.read_text(encoding="utf-8")):
            pass_("C1a", "control: Int32 export is bound as i32")
        else:
            broken("C1a", f"control bindings were not generated as expected (status {R.status})")
    else:
        broken("C1a", "could not build the control twin")
    if compiles("C1", f"{FX}/SpoofExports.lean"):
        env = lean_env(f"{TMP}/se", "raven_se", "main", f"{TMP}/se/bindings.odin", f"{TMP}/se/app")
        run("bind.C1", [RAVEN_LEAN, "bindings", f"{FX}/SpoofExports.lean"], env)
        bpath = Path(f"{TMP}/se/bindings.odin")
        btext = bpath.read_text(encoding="utf-8") if bpath.exists() else ""
        if R.status != 0:
            pass_("C1", f"rejected: {cause()}")
        elif has(sig, btext):
            pass_("C1", "bindings use the real signature")
        else:
            defect(
                "C1",
                "bindings trust an export table printed by the audited file (the real table is suppressed by shadowing getExportNameFor? in an open namespace): an Int32 export is bound as u32, and the C prototype check cannot tell them apart",
            )
            emit(f"        repro:    RAVEN_LEAN_OUT=... bin/raven-lean bindings {FX}/SpoofExports.lean")
            emit("        expected: raven_se_neg :: proc(a0: i32) -> i32, or a rejection")
            emit(f"        observed: {grep_first(r'^raven_se_neg :: proc', btext) or ''}")


# --- two modules in one process ------------------------------------------------------
def section_modules() -> None:
    section("D. two Lean modules built by raven-lean build in one process")
    for d in ("mm/a", "mm/b", "mm_out"):
        os.makedirs(f"{TMP}/{d}", exist_ok=True)
    shutil.copyfile(f"{HERE}/odin/mm/main.odin", f"{TMP}/mm/main.odin")
    for m in ("a", "b"):
        lib = f"raven_m{m}"
        up = m.upper()
        env = lean_env(f"{TMP}/mm_out", lib, f"mod_{m}", f"{TMP}/mm/{m}/bindings.odin", f"{TMP}/mm_out/stub_{m}")
        run(f"bind.mm_{m}", [RAVEN_LEAN, "bindings", f"{FX}/Mod{up}.lean"], env)
        if R.status != 0:
            broken("D0", f"bindings for Mod{up} failed")
            indent(tail(R.log, 5))
            return
        run(f"build.mm_{m}", [RAVEN_LEAN, "build", f"{FX}/Mod{up}.lean", f"{HERE}/odin/stub"], env)
        if R.status != 0:
            broken("D0", f"library build for Mod{up} failed")
            indent(tail(R.log, 5))
            return
        # the export must read the global that only the module initializer stores
        cfile = Path(f"{TMP}/mm_out/{lib}.c")
        ctext = cfile.read_text(encoding="utf-8", errors="replace") if cfile.exists() else ""
        ok = any(
            f"l_bias{up}" in ln and not ln.startswith("LEAN_EXPORT") and f"_init_l_bias{up}" not in ln
            for ln in ctext.splitlines()
        )
        if not ok:
            broken("D0", f"Mod{up} has no initializer-dependent constant; the fixture no longer measures initialization")
            return
    odin_link("build.mm", f"{TMP}/mm_bin", f"{TMP}/mm", f"{TMP}/mm_out")
    if R.status != 0:
        if re.search(r"raven_initialize|raven_is_initialized|redeclar|duplicate", R.log, re.I):
            pass_("D0", "two modules cannot be linked into one program (fails closed at build time)")
            indent(head(R.log, 3))
        else:
            broken("D0", "the two-module program does not build")
            indent(head(R.log, 8))
        return
    pass_("D0", "control: both libraries and the two-module program build; both modules have initializer-dependent constants")

    mm_bin = f"{TMP}/mm_bin"
    run("run.mm_both", [mm_bin, "both"])
    a_tag = "\n".join(l[len("A tag="):] for l in R.log.splitlines() if l.startswith("A tag="))
    b_tag = "\n".join(l[len("B tag="):] for l in R.log.splitlines() if l.startswith("B tag="))
    if R.status == 0 and a_tag == "000a0001" and b_tag == "000b0001" and has_line("INIT a=111 b=111", R.log):
        pass_("D1", "both modules initialized (idempotently) and both exports are correct")
    elif R.status == 0 and a_tag and b_tag:
        defect(
            "D1",
            "after raven_initialize() of BOTH modules returned 1, an export returns a value its theorem excludes: every library exports the same raven_initialize/raven_is_initialized symbols, so both packages bind to one library and the other module's initializer never runs",
        )
        emit("        repro:    link libraven_ma and libraven_mb (raven-lean build) into one Odin program; call both raven_initialize(), then both exports with 1")
        emit("        expected: A tag=000a0001 (theorem maTag_spec), B tag=000b0001 (theorem mbTag_spec)")
        emit(f"        observed: {semis(R.log)}")
    else:
        broken("D1", f"unexpected output (status {R.status}): {semis(head(R.log, 3))}")

    for mode in ("a_only", "b_only"):
        other = "A" if mode == "a_only" else "B"
        # (bash: other=B by default, A for b_only)
        other = "B" if mode == "a_only" else "A"
        run(f"run.mm_{mode}", [mm_bin, mode])
        has_tag = any(l.startswith(f"{other} tag=") for l in R.log.splitlines())
        if R.status != 0 and "called before a successful raven_initialize" in R.log and not has_tag:
            pass_(f"D2.{mode}", f"module {other} refuses to run before its own initialization")
        elif has_tag:
            defect(
                f"D2.{mode}",
                f"the initialization guard of module {other} is satisfied by the other module's initialization (shared raven_is_initialized symbol); its export runs uninitialized",
            )
            emit(f"        expected: panic 'called before a successful raven_initialize()' from module {other}'s wrapper")
            emit(f"        observed: {semis(R.log)} (the theorems say A tag=000a0001, B tag=000b0001)")
        else:
            broken(f"D2.{mode}", f"unexpected output (status {R.status}): {semis(head(R.log, 3))}")

    run("run.mm_diff", [mm_bin, "diff"])
    if R.status == 0 and has(r"^ABIDIFF cases=[0-9]+ mismatches=0$", R.log):
        pass_("C2", f"signed/Bool ABI differential: {grep_first(r'^ABIDIFF', R.log)} (Int8 division exhaustive, Int16/Int64/Bool edges)")
    elif has(r"^ABIDIFF", R.log):
        defect("C2", "generated bindings disagree with the reference on signed/Bool exports")
        indent(head(R.log, 6))
    else:
        broken("C2", f"differential did not run (status {R.status}): {semis(head(R.log, 2))}")


# --- contract ------------------------------------------------------------------------
def section_contract() -> None:
    section("E. Quint x Lean x Odin contract: controls, differential and mutation")
    checked = "examples/rate_limiter/lean_bindings.gen.odin"
    for d in ("rl", "rl_ib", "rl_diff_pkg"):
        os.makedirs(f"{TMP}/{d}", exist_ok=True)
    env = lean_env(f"{TMP}/rl", "raven_rl", "main", checked, f"{TMP}/rl/verify")
    run("build.rl", [RAVEN_LEAN, "build", "proofs/RateLimiter.lean", "examples/rate_limiter"], env)
    if R.status != 0:
        broken("E0", "clean triple-oracle runner does not build")
        indent(tail(R.log, 5))
        return
    run(
        "quint.rl",
        ["quint", "run", "specs/rate_limiter.qnt", "--backend", "rust", "--invariant", "safe",
         "--max-samples", "40", "--n-traces", "40", "--max-steps", "25", "--seed", "7",
         "--out-itf", f"{TMP}/traces/t_{{seq}}.itf.json", "--verbosity", "1"],
    )
    traces = sorted(str(p) for p in Path(f"{TMP}/traces").glob("t_*.itf.json"))
    if R.status != 0 or len(traces) != 40:
        broken("E0", f"expected 40 real Quint traces, got {len(traces)} (status {R.status})")
        return
    run("verify.rl", [f"{TMP}/rl/verify", *traces])
    if R.status == 0 and "Contract held on 40 traces" in R.log:
        pass_("E0", f"control: {R.log.splitlines()[-1] if R.log.splitlines() else ''}")
    else:
        broken("E0", f"clean runner rejects real traces (status {R.status})")
        indent(head(R.log, 5))
        return

    # E1: Lean vs Odin on a boundary grid, including states no trace reaches.
    for src in ("examples/rate_limiter/rate_limiter.odin", checked, f"{HERE}/odin/rl_diff/main.odin"):
        shutil.copy(src, f"{TMP}/rl_diff_pkg/")
    odin_link("build.rl_diff", f"{TMP}/rl/diff", f"{TMP}/rl_diff_pkg", f"{TMP}/rl")
    if R.status != 0:
        broken("E1", "differential program does not build")
        indent(head(R.log, 5))
        return
    run("run.rl_diff", [f"{TMP}/rl/diff"])
    if R.status == 0 and has(r"^RLDIFF cases=[0-9]+ mismatches=0$", R.log):
        pass_("E1", f"Lean == Odin on the full boundary grid: {grep_first(r'^RLDIFF', R.log)}")
    elif has(r"^RLDIFF", R.log):
        defect("E1", "the proven Lean semantics and the Odin implementation disagree outside the traces")
        indent(head(R.log, 6))
    else:
        broken("E1", f"differential did not run (status {R.status})")
    odin_link("build.rl_diff_mut", f"{TMP}/rl/diff_odin_mutant", f"{TMP}/rl_diff_pkg", f"{TMP}/rl",
              ["-define:RAVEN_RL_MUTANT=true"])
    run("run.rl_diff_mut", [f"{TMP}/rl/diff_odin_mutant"])
    if R.status == 1 and has(r"^RLDIFF cases=[0-9]+ mismatches=[1-9]", R.log):
        pass_("E1b", f"control: the differential kills the Odin mutant ({grep_first(r'^RLDIFF', R.log)})")
    else:
        broken("E1b", f"the differential does not see the Odin mutant (status {R.status})")

    # E2: every compared field, first and last state: a +1 perturbation of the
    # recorded Quint state must be reported against both implementations.
    n = 0
    missed = 0
    for field in ("tokens", "capacity", "consumed", "rejected"):
        for at in ("0", "last"):
            pout = f"{TMP}/traces/p_{field}_{at}.json"
            if not edit("perturb", traces[0], pout, at, field):
                broken("E2", "perturbation failed")
                return
            run(f"verify.p_{field}_{at}", [f"{TMP}/rl/verify", pout])
            n += 1
            if R.status == 0:
                missed += 1
                emit(f"        missed: {field} +1 at state {at}")
            elif not (
                R.status == 1
                and has(r"kind CONTRACT_DIVERGENCE", R.log)
                and has(r"oracles diverged: ODIN != QUINT, LEAN != QUINT$", R.log)
                and f"{field} [ODIN != QUINT]" in R.log
            ):
                broken("E2", f"perturbing {field} at state {at} failed for an unexpected cause (status {R.status})")
                indent(head(R.log, 6))
                return
    if missed == 0:
        pass_("E2", f"all {n} single-field perturbations of the Quint oracle are reported as ODIN != QUINT, LEAN != QUINT")
    else:
        defect("E2", f"{missed} of {n} perturbed Quint states replay as 'Contract held'")

    # E3: a state that is not a record.
    nr = f"{TMP}/traces/nonrecord.json"
    if edit("nonrecord", traces[0], nr):
        run("verify.nonrecord", [f"{TMP}/rl/verify", nr])
        if R.status == 1 and has(r"kind (PARSE|BAD_TRACE|DECODE)", R.log):
            pass_("E3", f"non-record state is a typed failure: {grep_first(r'kind ', R.log)}")
        elif R.status == 0:
            defect("E3", "the contract runner replays a trace whose state is not a record")
        else:
            defect(
                "E3",
                'the contract runner crashes (exit %d, no step diagnostic) on a trace whose second state is {"#set":[]}: contract_step does tr.states[i].(Record) unchecked'
                % R.status,
            )
            emit("        expected: exit 1 with 'kind PARSE|BAD_TRACE|DECODE'")
            emit(f"        observed: exit {R.status}; {one_line(head(R.log, 2))} ")
    else:
        broken("E3", "could not build the fixture")

    # B2..B4: RateLimiter with satAdd marked implemented_by a wrapping add. Every
    # proof is unchanged and still checks; the native semantics is different.
    section("B (continued). RateLimiter.lean with an implemented_by mutant of satAdd")
    mutant = f"{TMP}/lean/RlImplBy.lean"
    if not edit("subst", 
        "proofs/RateLimiter.lean", mutant,
        "def satAdd (a b : UInt32) : UInt32 :=",
        "def satAddFast (a b : UInt32) : UInt32 := a + b\n\n@[implemented_by satAddFast]\ndef satAdd (a b : UInt32) : UInt32 :=",
    ):
        broken("B2", "could not build the mutant")
        return
    if not compiles("B2", mutant):
        return
    run("prove.B2", [RAVEN_LEAN, "prove", mutant])
    if R.status != 0:
        pass_("B2", f"gate rejects the implemented_by mutant: {cause()}")
        return
    defect("B2", "raven-lean prove accepts RateLimiter.lean with satAdd @[implemented_by] a wrapping add: all saturation theorems are 'proved' for code that never runs")
    emit(f"        repro:    bin/raven-lean prove {mutant}")
    emit("        expected: non-zero exit")
    emit(f"        observed: exit 0, {R.log.splitlines()[-1] if R.log.splitlines() else ''}")
    env = lean_env(f"{TMP}/rl_ib", "raven_rl", "main", checked, f"{TMP}/rl_ib/verify")
    run("build.rl_ib", [RAVEN_LEAN, "build", mutant, "examples/rate_limiter"], env)
    if R.status != 0:
        pass_("B3", f"build gate rejects the mutant: {cause()}")
        return
    odin_link("build.rl_ib_diff", f"{TMP}/rl_ib/diff", f"{TMP}/rl_diff_pkg", f"{TMP}/rl_ib")
    run("run.rl_ib_diff", [f"{TMP}/rl_ib/diff"])
    if R.status == 1 and has(r"^RLDIFF cases=[0-9]+ mismatches=[1-9]", R.log):
        pass_("B3", f"control: the native mutant really differs from the proved semantics ({grep_first(r'^RLDIFF', R.log)})")
        m = grep_first(r"^MISMATCH", R.log)
        if m:
            indent(m)
    else:
        broken("B3", f"the mutant library behaves like the original (status {R.status})")
    run("verify.rl_ib", [f"{TMP}/rl_ib/verify", *traces])
    if R.status == 1 and has(r"oracles diverged: LEAN != QUINT, ODIN != LEAN$", R.log):
        pass_("B4", f"control: the trace contract catches the mutant the proof gate accepted ({(grep_first('oracles diverged', R.log) or '').lstrip(' ')})")
    elif R.status == 0:
        defect("B4", "the triple-oracle runner reports 'Contract held' for the implemented_by mutant on 40 real traces")
    else:
        broken("B4", f"unexpected runner result (status {R.status})")
        indent(head(R.log, 5))


def main() -> None:
    emit(f"adversarial bridge suite; root {ROOT}")
    for phase in (section_gate, section_semantics, section_abi, section_modules, section_contract):
        phase()


main()

np_, nd, nb = len(PASS_IDS), len(DEFECT_IDS), len(BROKEN_IDS)
status = 0
if nd > 0:
    status = 1
if nb > 0 or np_ == 0:
    status = 2
emit()
emit("== summary ==")
emit(f"pass={np_} defect={nd} broken={nb}")
if nd > 0:
    emit("defects: " + " ".join(DEFECT_IDS) + " ")
if nb > 0:
    emit("broken:  " + " ".join(BROKEN_IDS) + " ")
_logf.close()
status = _scratch.finish(status)
print(f"exit status: {status}")
sys.exit(status)
