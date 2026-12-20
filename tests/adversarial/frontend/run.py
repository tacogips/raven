#!/usr/bin/env python3
"""Adversarial regression suite for the raven-ir frontend (parser driver, typed
lowering) and the reference evaluator.
Findings: impl-plans/fable-frontend.md

    mise exec -- python tests/adversarial/frontend/run.py

Method: every differential fixture is (1) accepted by the same `odin check`
gate bin/raven-ir uses, (2) compiled and run natively, (3) loaded by the
production frontend and run by the production evaluator through a probe built
for this run. The two outputs must be identical line for line.

Deterministic, runs from any directory, writes only under a fresh
.raven/fable-frontend.XXXXXX directory (retained on failure or opt-in).
Production sources and .raven/raven-ir are never touched.

Result lines:
  PASS    <id>  a control agrees, or a former defect is fixed / now rejected
  DEFECT  <id>  the frontend accepts the program and computes something else
                than native Odin (the suite then exits 1)
  BROKEN  <id>  the harness could not make its measurement (exit 2)
  SKIP    <id>  a mutant that is not valid Odin or traps natively (not counted)
"""

from __future__ import annotations

import difflib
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
os.chdir(ROOT)
HERE = Path("tests/adversarial/frontend")
FXDIR = HERE / "fixtures"
(ROOT / ".raven").mkdir(exist_ok=True)
TMP = Path((_scratch := Scratch(ROOT / ".raven", "fable-frontend.")).path).resolve()
LOG = TMP / "run.log"
for sub in ("out", "mut", "tag"):
    (TMP / sub).mkdir()
FLAGS = ["-custom-attribute:raven_checked,raven_wrap"]
PROBE = TMP / "probe"

PASS_IDS: list[str] = []
DEFECT_IDS: list[str] = []
BROKEN_IDS: list[str] = []
SKIP_IDS: list[str] = []
_logf = open(LOG, "w", encoding="utf-8")


def emit(text: str = "") -> None:
    print(text, flush=True)
    _logf.write(text + "\n")
    _logf.flush()


def pass_(i: str, m: str) -> None:
    emit(f"PASS    {i}: {m}")
    PASS_IDS.append(i)


def defect(i: str, m: str) -> None:
    emit(f"DEFECT  {i}: {m}")
    DEFECT_IDS.append(i)


def broken(i: str, m: str) -> None:
    emit(f"BROKEN  {i}: {m}")
    BROKEN_IDS.append(i)


def skip(i: str, m: str) -> None:
    emit(f"SKIP    {i}: {m}")
    SKIP_IDS.append(i)


def section(*w: str) -> None:
    emit()
    emit("== " + " ".join(w) + " ==")


def indent_text(text: str) -> None:
    for line in text.splitlines():
        emit("        | " + line)


def read(p: Path) -> str:
    return p.read_text(encoding="utf-8", errors="replace")


def head_file(p: Path, n: int) -> None:
    indent_text("\n".join(read(p).splitlines()[:n]))


def meta(d: Path, key: str) -> str:
    try:
        for line in read(d / "meta").splitlines():
            if line.startswith(key + "="):
                return line[len(key) + 1:]
    except OSError:
        pass
    return ""


def run_to_file(argv: list[object], out: Path) -> int:
    """Run argv with stdout+stderr into out; return shell-style status."""
    with open(out, "wb") as fh:
        try:
            cp = subprocess.run([str(a) for a in argv], stdout=fh, stderr=subprocess.STDOUT, check=False)
        except OSError as e:
            fh.write(f"cannot execute {argv[0]}: {e}\n".encode())
            return 127
    return cp.returncode if cp.returncode >= 0 else 128 - cp.returncode


def run_capture(argv: list[object]) -> tuple[int, str]:
    try:
        cp = subprocess.run([str(a) for a in argv], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
    except OSError as e:
        return 127, f"cannot execute {argv[0]}: {e}"
    st = cp.returncode if cp.returncode >= 0 else 128 - cp.returncode
    return st, cp.stdout.decode("utf-8", "replace").rstrip("\n")


def odin_check_file(case: Path, gate: Path) -> bool:
    return run_to_file(["odin", "check", case, "-file", "-no-entry-point", *FLAGS], gate) == 0


def diff_lines(a: Path, b: Path) -> list[str]:
    """Changed lines like diff(1): '< line' for A only, '> line' for B only."""
    la = read(a).splitlines()
    lb = read(b).splitlines()
    out = []
    for d in difflib.ndiff(la, lb):
        if d.startswith("- "):
            out.append("< " + d[2:])
        elif d.startswith("+ "):
            out.append("> " + d[2:])
    return out


def labels_differ(a: Path, b: Path) -> list[str]:
    labels = set()
    for line in diff_lines(a, b):
        m = re.match(r"^[<>] ([^ ]*)", line)
        if m and m.group(1):
            labels.add(m.group(1))
    return sorted(labels)


def show_diff(a: Path, b: Path) -> None:
    for line in diff_lines(a, b):
        indent_text(("native: " if line[0] == "<" else "raven:  ") + line[2:])


class M:
    err = ""
    detail: Path | None = None


def measure(d: Path, base: Path, *probe_flags: str) -> None:
    """gate, native run, evaluator run. Sets M.err (non-empty = harness failure)."""
    M.err = ""
    b = str(base)
    gate = Path(b + ".gate")
    if not odin_check_file(d / "case.odin", gate):
        M.err = "odin check rejects the fixture"
        M.detail = gate
        return
    bld = Path(b + ".build")
    if run_to_file(["odin", "build", d, f"-out:{b}.bin", "-o:none", *FLAGS], bld) != 0:
        M.err = "native build failed"
        M.detail = bld
        return
    nat = Path(b + ".native")
    st = run_to_file([b + ".bin"], nat)
    if st != 0:
        M.err = f"native program exited {st}"
        M.detail = nat
        return
    rv = Path(b + ".raven")
    st = run_to_file([PROBE, "eval", *probe_flags, d / "case.odin", d / "calls.txt"], rv)
    if st != 0:
        M.err = f"probe exited {st}"
        M.detail = rv
        return


def has_reject(p: Path) -> bool:
    return any(line.startswith("REJECT") for line in read(p).splitlines())


def line_count(p: Path) -> int:
    return len(p.read_bytes().splitlines())


def same(a: Path, b: Path) -> bool:
    return a.read_bytes() == b.read_bytes()


def control(i: str, name: str) -> None:
    base = TMP / "out" / name
    measure(FXDIR / name, base)
    if M.err:
        broken(i, f"{name}: {M.err}")
        head_file(M.detail, 8)
        return
    raven = Path(f"{base}.raven")
    native = Path(f"{base}.native")
    if has_reject(raven):
        defect(i, f"positive control {name} is rejected: {read(raven).splitlines()[0]}")
        return
    if same(native, raven):
        pass_(i, f"{name}: evaluator equals native Odin on {line_count(native)} calls")
    else:
        defect(i, f"positive control {name} diverges from native Odin")
        show_diff(native, raven)


# --- minimal sed `s/PAT/REP/` (POSIX BRE, first match per line) -----------------
def _split_sed(expr: str) -> tuple[str, str]:
    if not expr.startswith("s/"):
        raise ValueError(f"unsupported sed expression: {expr}")
    parts: list[str] = []
    cur = ""
    i = 2
    while i < len(expr):
        c = expr[i]
        if c == "\\" and i + 1 < len(expr):
            cur += expr[i:i + 2]
            i += 2
            continue
        if c == "/":
            parts.append(cur)
            cur = ""
            i += 1
            continue
        cur += c
        i += 1
    parts.append(cur)
    # parts: PAT, REP, FLAGS(trailing text)
    if len(parts) != 3 or parts[2] != "":
        raise ValueError(f"unsupported sed expression: {expr}")
    return parts[0], parts[1]


def _bre(pat: str) -> str:
    out = ""
    i = 0
    n = len(pat)
    while i < n:
        c = pat[i]
        if c == "\\":
            if i + 1 >= n:
                raise ValueError("trailing backslash")
            nx = pat[i + 1]
            if nx == "/":
                out += "/"
            elif nx in "*.[]^$\\+?|(){}":
                if nx in "+?|(){}":
                    raise ValueError(f"unsupported BRE escape \\{nx}")
                out += re.escape(nx)
            else:
                raise ValueError(f"unsupported BRE escape \\{nx}")
            i += 2
            continue
        if c == ".":
            out += "."
        elif c == "*":
            out += re.escape("*") if i == 0 else "*"
        elif c == "^":
            out += "^" if i == 0 else re.escape("^")
        elif c == "$":
            out += "$" if i == n - 1 else re.escape("$")
        elif c == "[":
            raise ValueError("bracket expressions unsupported")
        else:
            out += re.escape(c)
        i += 1
    return out


def sed_apply(expr: str, text: str) -> str:
    pat, rep = _split_sed(expr)
    rx = re.compile(_bre(pat))
    pieces: list[str | int] = []
    i = 0
    cur = ""
    while i < len(rep):
        c = rep[i]
        if c == "\\":
            if i + 1 < len(rep) and rep[i + 1] == "/":
                cur += "/"
                i += 2
                continue
            raise ValueError(f"unsupported sed replacement escape in {expr}")
        if c == "&":
            pieces.append(cur)
            pieces.append(0)
            cur = ""
        else:
            cur += c
        i += 1
    pieces.append(cur)

    def repl(m: re.Match[str]) -> str:
        return "".join(m.group(0) if isinstance(p, int) else p for p in pieces)

    out = []
    for line in text.splitlines(keepends=True):
        body = line[:-1] if line.endswith("\n") else line
        end = line[len(body):]
        out.append(rx.sub(repl, body, count=1) + end)
    return "".join(out)


def mutants(i: str, name: str) -> None:
    n = 0
    fxd = FXDIR / name
    for expr in read(fxd / "mutations.txt").splitlines():
        if not expr:
            continue
        n += 1
        d = TMP / "mut" / f"{name}.{n}"
        base = TMP / "out" / f"{name}.m{n}"
        d.mkdir(parents=True, exist_ok=True)
        shutil.copy(fxd / "native.odin", d)
        shutil.copy(fxd / "calls.txt", d)
        orig = fxd / "case.odin"
        mutated = sed_apply(expr, orig.read_text(encoding="utf-8"))
        (d / "case.odin").write_text(mutated, encoding="utf-8")
        if mutated == orig.read_text(encoding="utf-8"):
            broken(f"{i}.{n}", f"mutation '{expr}' does not apply to {name}")
            continue
        measure(d, base)
        if M.err:
            skip(f"{i}.{n}", f"mutant '{expr}': {M.err}")
            continue
        raven = Path(f"{base}.raven")
        native = Path(f"{base}.native")
        if has_reject(raven):
            skip(f"{i}.{n}", f"mutant '{expr}' is outside the fragment: {read(raven).splitlines()[0]}")
            continue
        lines = line_count(native)
        killed = "equivalent on these inputs"
        if not same(native, TMP / "out" / f"{name}.native"):
            killed = "changes native output"
        if same(native, raven):
            pass_(f"{i}.{n}", f"mutant '{expr}' ({killed}): evaluator equals native on {lines} calls")
        else:
            defect(f"{i}.{n}", f"mutant '{expr}' of {name} diverges from native Odin")
            show_diff(native, raven)


def finding(i: str, name: str) -> None:
    base = TMP / "out" / name
    fxd = FXDIR / name
    sev = meta(fxd, "severity")
    title = meta(fxd, "title")
    ctl = f" {meta(fxd, 'controls')} "
    measure(fxd, base)
    if M.err:
        broken(i, f"{name}: {M.err}")
        head_file(M.detail, 8)
        return
    raven = Path(f"{base}.raven")
    native = Path(f"{base}.native")
    if has_reject(raven):
        pass_(i, f"{name} is now rejected (fail closed): {read(raven).splitlines()[0]}")
        return
    bad = ""
    for lab in labels_differ(native, raven):
        if f" {lab} " in ctl:
            bad += " " + lab
    if bad:
        broken(i, f"{name}: positive control line(s){bad} diverge; measurement not trusted")
        show_diff(native, raven)
        return
    if same(native, raven):
        pass_(i, f"{name}: evaluator equals native Odin (fixed)")
    else:
        defect(i, f"[{sev}] {title}")
        emit(f"        fixture: {FXDIR / name / 'case.odin'} (accepted by odin check and by the frontend)")
        show_diff(native, raven)


def main() -> None:
    emit(f"raven frontend adversarial suite; artifacts in {TMP}")
    _, v = run_capture(["odin", "version"])
    emit(v)

    section("probe")
    pb = TMP / "probe.build"
    if run_to_file(["odin", "build", HERE / "probe", f"-out:{PROBE}", "-o:minimal", *FLAGS], pb) == 0:
        pass_("P0", "probe built from the production ir package")
    else:
        broken("P0", "probe does not build")
        head_file(pb, 20)
        return

    section("positive controls: evaluator equals native Odin")
    control("C1", "c01_arith")
    control("C2", "c02_scope_enum")
    control("C3", "c03_state")

    section("positive control: documented fault semantics")
    base = TMP / "out" / "c04_faults"
    gate = Path(f"{base}.gate")
    c4 = FXDIR / "c04_faults"
    if not odin_check_file(c4 / "case.odin", gate):
        broken("C4", "odin check rejects c04_faults")
        head_file(gate, 8)
    else:
        rv = Path(f"{base}.raven")
        run_to_file([PROBE, "eval", c4 / "case.odin", c4 / "calls.txt"], rv)
        if same(rv, c4 / "expected.txt"):
            pass_("C4", "faults, rollback, short circuit and @(raven_checked)/@(raven_wrap) as documented")
        else:
            defect("C4", "documented fault semantics changed")
            for line in diff_lines(c4 / "expected.txt", rv):
                emit("        | " + line)

    section("negative controls: documented unsupported syntax is rejected")
    n = 0
    for f in sorted((FXDIR / "reject").glob("*.odin")):
        n += 1
        first = read(f).splitlines()[0] if read(f) else ""
        want = first[len("// expect: "):] if first.startswith("// expect: ") else ""
        gate = TMP / "out" / f"reject.{n}.gate"
        if not odin_check_file(f, gate):
            broken(f"R{n}", f"{f.name} is not valid Odin")
            head_file(gate, 6)
            continue
        _, out = run_capture([PROBE, "check", f])
        if out.startswith("REJECT") and f" {want} " in f" {out[len('REJECT'):]} ":
            pass_(f"R{n}", f"{f.name} rejected with {want}")
        elif out == "ACCEPT":
            defect(f"R{n}", f"{f.name} is accepted; expected {want}")
        else:
            broken(f"R{n}", f"{f.name}: expected {want}, observed: {out}")

    section("mutants of the controls: evaluator must follow native Odin")
    mutants("M1", "c01_arith")
    mutants("M2", "c02_scope_enum")
    mutants("M3", "c03_state")

    section("findings: accepted programs with a different native result")
    finding("F1", "f01_update_decl_scope")
    finding("F2", "f02_ret_tmp_capture")
    finding("F3", "f03_builtin_type_shadow")
    finding("F4", "f04_bool_literal_shadow")
    finding("F5", "f05_enum_member_scope")
    finding("F6", "f06_state_value_alias")
    finding("F7", "f07_const_clamp")

    section("finding: contradictory overflow-mode attributes")
    base = TMP / "out" / "f08_mode_attr"
    gate = Path(f"{base}.gate")
    f8 = FXDIR / "f08_mode_attr"
    if not odin_check_file(f8 / "case.odin", gate):
        broken("F8", "odin check rejects f08_mode_attr")
        head_file(gate, 8)
    else:
        rv = Path(f"{base}.raven")
        run_to_file([PROBE, "eval", f8 / "case.odin", f8 / "calls.txt"], rv)
        rl = read(rv).splitlines()
        if has_reject(rv):
            pass_("F8", f"contradictory attributes are rejected: {rl[0]}")
        elif "checked fault=Overflow" in rl and any(l.startswith("wrap ret=44 ") for l in rl):
            defect("F8", "[MEDIUM] @(raven_checked) with @(raven_wrap), and @(raven_checked=false), are accepted; the mode is picked silently")
            emit("        fixture: " + str(f8 / "case.odin") + "; 200+100 as u8 (fault=Overflow means checked, ret=44 means wrap)")
            indent_text("\n".join(l for l in rl if re.match(r"^(both|both_rev|negated) ", l)))
        else:
            broken("F8", "attribute controls (checked/wrap) did not behave as documented")
            indent_text(read(rv))

    section("finding: files excluded by Odin build tags are extracted")
    base = TMP / "out" / "f09_build_tag"
    f9 = FXDIR / "f09_build_tag"
    pkg = f9 / "pkg"
    (TMP / "tag" / "real").mkdir(parents=True, exist_ok=True)
    (TMP / "tag" / "ghost").mkdir(parents=True, exist_ok=True)
    for src in sorted(pkg.glob("*.odin")):
        shutil.copy(src, TMP / "tag" / "real")
        shutil.copy(src, TMP / "tag" / "ghost")
    shutil.copy(f9 / "use_real.odin.txt", TMP / "tag" / "real" / "driver.odin")
    shutil.copy(f9 / "use_ghost.odin.txt", TMP / "tag" / "ghost" / "driver.odin")
    gate = Path(f"{base}.gate")
    real = Path(f"{base}.real")
    ghost = Path(f"{base}.ghost")
    if run_to_file(["odin", "check", pkg, "-no-entry-point", *FLAGS], gate) != 0:
        broken("F9", "odin check rejects the package")
        head_file(gate, 8)
    elif run_to_file(["odin", "check", TMP / "tag" / "real"], real) != 0:
        broken("F9", "control driver calling real() does not compile")
        head_file(real, 8)
    elif run_to_file(["odin", "check", TMP / "tag" / "ghost"], ghost) == 0:
        broken("F9", "Odin compiles ghost(); the build tag is not excluding the file")
    else:
        rv = Path(f"{base}.raven")
        run_to_file([PROBE, "eval", pkg, f9 / "calls.txt"], rv)
        text = read(rv)
        if any(l.startswith("ghost ret=2 ") for l in text.splitlines()):
            defect("F9", "[LOW] a '#+build ignore' file is loaded: procedure ghost() exists in the IR but not in the native package")
            emit(f"        package: {pkg}")
            first_err = next((l for l in read(ghost).splitlines() if "Error" in l), "")
            indent_text(f"native: {first_err}\n" + "\n".join("raven:  " + l for l in text.splitlines()))
        elif has_reject(rv) or "no procedure ghost" in text:
            pass_("F9", f"the excluded file is not extracted: {text.splitlines()[0] if text else ''}")
        else:
            broken("F9", "unexpected probe output")
            indent_text(text)


def summarize() -> int:
    np_, nd, nb, ns = len(PASS_IDS), len(DEFECT_IDS), len(BROKEN_IDS), len(SKIP_IDS)
    status = 0
    if nd > 0:
        status = 1
    if nb > 0:
        status = 2
    emit()
    emit(f"summary: {np_} pass, {nd} defect, {nb} broken, {ns} skipped")
    if nd > 0:
        emit("defects: " + " ".join(DEFECT_IDS) + " ")
    if nb > 0:
        emit("broken: " + " ".join(BROKEN_IDS) + " ")
    return status


if __name__ == "__main__":
    try:
        main()
    finally:
        code = summarize()
        _logf.close()
    code = _scratch.finish(code)
    print(f"exit status: {code}")
    sys.exit(code)
