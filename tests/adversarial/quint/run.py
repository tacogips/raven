#!/usr/bin/env python3
"""Adversarial regression suite for the Odin -> Quint extractor (ir/emit_quint.odin).
Findings: impl-plans/fable-quint.md

  mise exec -- python tests/adversarial/quint/run.py            # everything, about 6 minutes
  mise exec -- python tests/adversarial/quint/run.py q26 c03    # fixtures by name prefix
  mise exec -- python tests/adversarial/quint/run.py tooling    # determinism and check-quint only

Method per fixture (tests/adversarial/quint/fixtures/<name>/):
  1. `odin check case.odin -file -no-entry-point` (the gate raven-ir uses)
  2. native build of case.odin + native.odin; the program prints, per call,
       <Quint expression> TAB <value native Odin computed, in Quint syntax>
  3. `raven-ir extract-quint case.odin` with a raven-ir built for this run
  4. `quint typecheck` of the generated module
  5. every expression is evaluated by `quint repl` against the generated module
     with Rust (set RAVEN_COMPARE_TYPESCRIPT=1 for a second evaluator); printed values are compared
     textually with the native column
  6. `raven-ir quint-vectors` + `quint test`: IR reference evaluator vs Quint
documented.tsv holds calls whose native behaviour is a trap; the expected value
there is the documented fault semantics (ir/eval.odin), not an oracle. A third
column `ctl` marks a call that must agree even in a finding fixture.
Further checks: sed-style mutants of the Odin controls (the sed scripts are
applied in-process), edits of the generated Quint (the detector must see
them), `quint run` of a hand-written driver with an independent range
invariant, check-quint and determinism.

Writes only under a fresh .raven/fable_quint_py_XXXXXX (holds run.log and
every generated file). Never touches .raven/raven-ir or production sources.
No Apalache, no TLC, no network. No shell: every subprocess is an argv list.
A per-command timeout (RAVEN_QUINT_CMD_TIMEOUT, default 900 s; status 124) is a
harness guard.

Result lines:
  PASS    <id>  control agrees / former defect fixed or now rejected loudly
  DEFECT  <id>  generated Quint is invalid or computes something else than
                native Odin (suite exits 1)
  BROKEN  <id>  the harness could not measure (suite exits 2)
  SKIP    <id>  mutant that is not valid Odin / outside the fragment
"""

from __future__ import annotations

import os
import re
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
import time
from dataclasses import dataclass, replace
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
os.chdir(ROOT)
HERE = "tests/adversarial/quint"
FXDIR = HERE + "/fixtures"
FLAGS = ["-custom-attribute:raven_checked,raven_wrap"]
CMD_TIMEOUT = int(os.environ.get("RAVEN_QUINT_CMD_TIMEOUT", "900"))
(ROOT / ".raven").mkdir(exist_ok=True)
TMP = os.path.relpath((_scratch := Scratch(ROOT / ".raven", "fable_quint_py_")).path, ROOT)
LOG = TMP + "/run.log"
IR = TMP + "/raven-ir"
START = time.monotonic()

PASS_IDS: set[str] = set()
DEFECT_IDS: set[str] = set()
BROKEN_IDS: set[str] = set()
SKIP_IDS: set[str] = set()
_logf = open(LOG, "w", encoding="utf-8")

BACKENDS = ["rust"]
if os.environ.get("RAVEN_COMPARE_TYPESCRIPT") == "1":
    BACKENDS.append("typescript")
BATCH = 40
FILTERS: list[str] = sys.argv[1:]

# state set by prepare()/compare()
P_STATE = ""
P_DETAIL = ""
P_REPL_DETAIL: tuple[str, ...] = ()
P_MOD = ""
P_NATIVE = 0
D_N = 0


def emit(text: str = "") -> None:
    print(text, flush=True)
    _logf.write(text + "\n")
    _logf.flush()


def secs() -> int:
    return int(time.monotonic() - START)


def pass_(i: str, msg: str) -> None:
    emit(f"PASS    {i}: {msg}")
    PASS_IDS.add(i)


def defect(i: str, msg: str) -> None:
    emit(f"DEFECT  {i}: {msg}")
    DEFECT_IDS.add(i)


def broken(i: str, msg: str) -> None:
    emit(f"BROKEN  {i}: {msg}")
    BROKEN_IDS.add(i)


def skip(i: str, msg: str) -> None:
    emit(f"SKIP    {i}: {msg}")
    SKIP_IDS.add(i)


def section(title: str) -> None:
    emit()
    emit(f"== {title} == (t+{secs()}s)")


def indent_lines(lines) -> None:
    for ln in lines:
        emit("        | " + ln)


def indent_text(text: str) -> None:
    indent_lines(text.splitlines())


def selected(name: str) -> bool:
    if not FILTERS:
        return True
    return any(name.startswith(f) for f in FILTERS)


# ------------------------------------------------------------------ io helpers

def run(argv, out=None, err=None, stdin=None, cwd=None) -> int:
    """Run argv (never a shell). out: file receiving stdout (and stderr unless err
    is given); out=None discards output. Returns the exit status (124: timeout)."""
    fo = open(out, "w", encoding="utf-8", errors="replace") if out else subprocess.DEVNULL
    fe = subprocess.STDOUT if out else subprocess.DEVNULL
    if err:
        fe = open(err, "w", encoding="utf-8", errors="replace")
    fi = open(stdin, "rb") if stdin else subprocess.DEVNULL
    try:
        r = subprocess.run(argv, stdout=fo, stderr=fe, stdin=fi, cwd=cwd, timeout=CMD_TIMEOUT)
        return r.returncode
    except subprocess.TimeoutExpired:
        return 124
    except OSError as e:
        if out:
            fo.write(f"cannot run {argv[0]}: {e}\n")
        return 127
    finally:
        for f in (fo, fe, fi):
            if hasattr(f, "close"):
                f.close()


def capture(argv) -> str:
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=CMD_TIMEOUT)
        return r.stdout + r.stderr
    except (OSError, subprocess.TimeoutExpired):
        return ""


def rd(path) -> str:
    try:
        return Path(path).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def rdlines(path) -> list[str]:
    return rd(path).splitlines()


def wr(path, lines) -> None:
    Path(path).write_text("".join(ln + "\n" for ln in lines), encoding="utf-8")


def nlines(path) -> int:
    try:
        return Path(path).read_bytes().count(b"\n")
    except OSError:
        return 0


def same_file(a, b) -> bool:
    try:
        return Path(a).read_bytes() == Path(b).read_bytes()
    except OSError:
        return False


def meta(d: str, key: str) -> str:
    for ln in rdlines(f"{d}/meta"):
        if ln.startswith(key + "="):
            return ln[len(key) + 1:]
    return ""


def grep_q(pattern: str, path) -> bool:
    return re.search(pattern, rd(path), re.M) is not None


def head(path, n: int) -> list[str]:
    return rdlines(path)[:n]


# ------------------------------------------------------------------ sed subset

def _bre_to_py(pat: str, delim: str) -> str:
    out = []
    i = 0
    n = len(pat)
    while i < n:
        c = pat[i]
        if c == "\\" and i + 1 < n:
            d = pat[i + 1]
            out.append(re.escape(d))  # \/ \& \* \. \<delim> ... are literals
            i += 2
            continue
        if c == ".":
            out.append(".")
        elif c == "*" and i > 0:
            out.append("*")
        elif c == "^" and i == 0:
            out.append("^")
        elif c == "$" and i == n - 1:
            out.append("$")
        else:
            out.append(re.escape(c))
        i += 1
    return "".join(out)


def _split_s(expr: str):
    """Split `sXpatXreplX` on unescaped X; return (pat, repl)."""
    assert expr.startswith("s") and len(expr) > 1, expr
    delim = expr[1]
    parts: list[str] = []
    cur: list[str] = []
    i = 2
    while i < len(expr):
        c = expr[i]
        if c == "\\" and i + 1 < len(expr):
            cur.append(c + expr[i + 1])
            i += 2
            continue
        if c == delim:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(c)
        i += 1
    if cur:
        parts.append("".join(cur))
    assert len(parts) >= 2, expr
    return delim, parts[0], parts[1]


def sed_s(expr: str, text: str) -> str:
    """Apply one `s/pat/repl/` (first match per line, POSIX BRE subset) to text."""
    delim, pat, repl = _split_s(expr)
    rx = re.compile(_bre_to_py(pat, delim))

    def unesc(m):
        r = []
        i = 0
        while i < len(repl):
            c = repl[i]
            if c == "\\" and i + 1 < len(repl):
                r.append(repl[i + 1])
                i += 2
                continue
            r.append(m.group(0) if c == "&" else c)
            i += 1
        return "".join(r)

    out = []
    for line in text.splitlines(keepends=True):
        nl = "\n" if line.endswith("\n") else ""
        body = line[: len(line) - len(nl)]
        out.append(rx.sub(unesc, body, count=1) + nl)
    return "".join(out)


# ------------------------------------------------------------------ REPL

_ANSI = re.compile(r"\x1b\[[0-9;]*m")


@dataclass(frozen=True)
class ReplResult:
    phase: str
    backend: str
    inp: str
    out: str
    raw: str
    status: int | None = None
    submitted: int | None = None
    prompts: int | None = None
    terminated: bool | None = None
    answers: tuple[str, ...] = ()
    raw_text: str | None = None
    reasons: tuple[str, ...] = ()


def status_text(status: int | None) -> str:
    if status is None:
        return "unavailable"
    if status == 124:
        return "124 (harness timeout value, also a possible child exit status)"
    if status == 127:
        return "127 (harness launch failure value, also a possible child exit status)"
    return str(status)


def submitted_lines(inp: str) -> int:
    with open(inp, "rb") as stream:
        return sum(1 for _ in stream)


def repl_raw(qnt: str, mod: str, inp: str, backend: str, out: str, *, phase: str) -> ReplResult:
    """Capture status and framing for exactly one invocation."""
    inp = str(ROOT / inp) if not os.path.isabs(inp) else inp
    result = ReplResult(phase, backend, inp, out, out + ".raw")
    try:
        Path(out).unlink(missing_ok=True)
        Path(result.raw).unlink(missing_ok=True)
        submitted = submitted_lines(inp)
    except OSError as exc:
        return replace(result, reasons=(f"REPL setup failed: {exc}",))
    result = replace(result, submitted=submitted)
    if not submitted:
        return replace(result, reasons=("no submitted lines",))

    qnt_dir, qnt_base = os.path.split(qnt)
    reasons = []
    try:
        status = run(["quint", "repl", "--backend", backend, "-r", f"{qnt_base}::{mod}"],
                     out=result.raw, stdin=inp, cwd=qnt_dir or ".")
    except OSError as exc:
        status = None
        reasons.append(f"REPL setup failed: {exc}")
    if status is not None and status != 0:
        reasons.append("REPL returned nonzero status")

    result = replace(result, status=status)
    try:
        raw_text = Path(result.raw).read_bytes().decode("utf-8", errors="replace")
    except OSError as exc:
        reasons.append(f"cannot read raw transcript: {exc}")
        return replace(result, reasons=tuple(reasons))

    parts = _ANSI.sub("", raw_text).split(">>> ")[1:]  # discard banner
    prompts = len(parts)
    terminated = bool(parts) and not parts[-1].strip()
    if not prompts:
        reasons.append("no prompt")
    if not terminated:
        reasons.append("no terminal prompt after the last answer")
    answers = tuple(" ".join(part.split()) for part in (parts[:-1] if terminated else parts))
    if len(answers) < submitted:
        reasons.append("too few answers")
    elif len(answers) > submitted:
        reasons.append("too many answers")
    if "" in answers:
        reasons.append(f"blank answer at index {answers.index('') + 1}")
    try:
        wr(out, answers)
    except OSError as exc:
        reasons.append(f"cannot save normalized answers: {exc}")
    return replace(result, prompts=prompts, terminated=terminated, answers=answers,
                   raw_text=raw_text, reasons=tuple(reasons))


def repl_failure_detail(name: str, result: ReplResult, detail: str) -> tuple[str, ...]:
    submitted = "unavailable" if result.submitted is None else result.submitted
    prompts = "unavailable" if result.prompts is None else result.prompts
    answers = "unavailable" if result.prompts is None else len(result.answers)
    terminated = {True: "yes", False: "no", None: "unavailable"}[result.terminated]
    lines = [
        f"{name}: backend={result.backend}, phase={result.phase}, status={status_text(result.status)}, "
        f"submitted={submitted}, prompts={prompts}, answers={answers}, terminal prompt={terminated}. "
        + ". ".join(result.reasons),
        f"input={result.inp}, normalized={result.out}, raw={result.raw}",
    ]
    raw = result.raw_text
    if raw is None:
        lines.append("raw transcript: <missing or unreadable>")
    elif not raw:
        lines.append("raw transcript: <empty>")
    elif len(raw) <= 800:
        lines.append(f"raw transcript: {ascii(raw)}")
    else:
        lines.extend([f"raw transcript start: {ascii(raw[:400])}",
                      f"<{len(raw) - 800} characters omitted>",
                      f"raw transcript end: {ascii(raw[-400:])}"])
    try:
        Path(detail).unlink(missing_ok=True)
        wr(detail, lines)
    except OSError as exc:
        lines.append(f"cannot write REPL detail {detail}: {exc}")
    return tuple(lines)


def _tsv_cols(path):
    c1, c2 = [], []
    for ln in rdlines(path):
        f = ln.split("\t")
        c1.append(f[0])
        c2.append(re.sub(r"\s+$", "", f[1] if len(f) > 1 else ln))
    return c1, c2


def _nows(s: str) -> str:
    return s.replace(" ", "").replace("\t", "")


def repl_eval(qnt: str, mod: str, exprs: str, want: str, backend: str, out: str) -> ReplResult | None:
    """Compare complete tuples, then evaluate each call in the differing tuples."""
    batch_in = out + ".batch.in"
    batch_out = out + ".batch.got"
    result = ReplResult("batch", backend, batch_in, batch_out, batch_out + ".raw")
    try:
        for suffix in ("", ".redo.in", ".redo.got", ".redo.got.raw", ".redo.got.x",
                       ".redo.batches", ".batch.in", ".batch.want", ".batch.got", ".batch.got.raw"):
            Path(out + suffix).unlink(missing_ok=True)
        e = Path(exprs).read_text(encoding="utf-8", errors="replace").splitlines()
        w = Path(want).read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError as exc:
        return replace(result, reasons=(f"batch setup failed: {exc}",))
    if len(e) != len(w):
        return replace(result, reasons=(f"{len(e)} expressions in {exprs}, {len(w)} expectations in {want}",))

    bi, bw = [], []
    for i in range(0, len(e), BATCH):
        j = min(i + BATCH - 1, len(e) - 1)
        bi.append("(" + ", ".join(e[i:j + 1]) + ", true)")
        bw.append("(" + ", ".join(w[i:j + 1]) + ", true)")
    try:
        wr(batch_in, bi)
        wr(out + ".batch.want", bw)
    except OSError as exc:
        return replace(result, reasons=(f"batch setup failed: {exc}",))
    result = repl_raw(qnt, mod, batch_in, backend, batch_out, phase="batch")
    if result.reasons:
        return result

    bad = [k + 1 for k, (expected, actual) in enumerate(zip(bw, result.answers))
           if _nows(expected) != _nows(actual)]
    badset = set(bad)
    redo_in = out + ".redo.in"
    redo_out = out + ".redo.got"
    redo_exprs = [x for k, x in enumerate(e) if (k // BATCH + 1) in badset]
    try:
        wr(out + ".redo.batches", [str(k) for k in bad])
        wr(redo_in, redo_exprs)
    except OSError as exc:
        return ReplResult("redo", backend, redo_in, redo_out, redo_out + ".raw",
                          reasons=(f"redo setup failed: {exc}",))
    redo = ()
    if bad:
        result = repl_raw(qnt, mod, redo_in, backend, redo_out, phase="redo")
        if result.reasons:
            return result
        redo = result.answers

    if len(redo) != len(redo_exprs):
        return replace(result, phase="final",
                       reasons=(f"assembly needs {len(redo_exprs)} redo answers, got {len(redo)}",))
    it = iter(redo)
    res = []
    for k, line in enumerate(w):
        if (k // BATCH + 1) in badset:
            res.append(next(it))
        else:
            res.append(line)
    try:
        wr(out + ".redo.got.x", redo)
        wr(out, res)
        count = Path(out).read_bytes().count(b"\n")
    except OSError as exc:
        return replace(result, phase="final", reasons=(f"cannot assemble {out}: {exc}",))
    if count != len(e):
        return replace(result, phase="final", reasons=(f"{out}: expected {len(e)} final lines, got {count}",))
    return None


def compare(base: str, backend: str) -> None:
    global D_N
    ex = rdlines(base + ".exprs")
    wa = rdlines(base + ".want")
    go = rdlines(f"{base}.{backend}")
    n = max(len(ex), len(wa), len(go))
    ex += [""] * (n - len(ex))
    wa += [""] * (n - len(wa))
    go += [""] * (n - len(go))
    diff = []
    cnt = 0
    for k in range(n):
        if wa[k] != go[k]:
            lab = "native:    " if k + 1 <= P_NATIVE else "documented:"
            diff.append(f"{ex[k]}\n        {lab} {wa[k]}\n        quint:      {go[k]}\n")
            cnt += 1
    Path(f"{base}.{backend}.diff").write_text("".join(diff), encoding="utf-8")
    D_N = cnt


# ------------------------------------------------------------------ prepare

def prepare(name: str, d: str, base: str) -> None:
    global P_STATE, P_DETAIL, P_REPL_DETAIL, P_MOD, P_NATIVE
    P_STATE = P_DETAIL = ""
    P_REPL_DETAIL = ()
    extra: list[str] = []
    mod = ""
    for ln in rdlines(f"{d}/case.odin"):
        m = re.match(r"package ([A-Za-z_0-9]*)", ln)
        if m:
            mod = m.group(1)
            break
    if meta(d, "checked") == "1":
        extra.append("--checked")
    if meta(d, "module"):
        mod = meta(d, "module")
        extra += ["--module", mod]
    P_MOD = mod
    if run(["odin", "check", f"{d}/case.odin", "-file", "-no-entry-point", *FLAGS], out=base + ".gate") != 0:
        P_STATE, P_DETAIL = "gate-fail", base + ".gate"
        return
    wr(base + ".tsv", [])
    if Path(f"{d}/native.odin").exists():
        if run(["odin", "build", d, f"-out:{base}.bin", "-o:none", *FLAGS], out=base + ".build") != 0:
            P_STATE, P_DETAIL = "native-fail", base + ".build"
            return
        if run([base + ".bin"], out=base + ".tsv", err=base + ".native.err") != 0:
            P_STATE, P_DETAIL = "native-fail", base + ".native.err"
            return
    P_NATIVE = nlines(base + ".tsv")
    if Path(f"{d}/documented.tsv").exists():
        with open(base + ".tsv", "a", encoding="utf-8") as f:
            for ln in rdlines(f"{d}/documented.tsv"):
                if not ln.startswith("#"):
                    f.write(ln + "\n")
    c1, c2 = _tsv_cols(base + ".tsv")
    wr(base + ".exprs", c1)
    wr(base + ".want", c2)
    os.makedirs(base + ".q", exist_ok=True)
    if run([IR, "extract-quint", *extra, f"{d}/case.odin", "-o", f"{base}.q/{mod}.qnt"], out=base + ".extract") != 0:
        P_STATE, P_DETAIL = "rejected", base + ".extract"
        return
    if run(["quint", "typecheck", f"{base}.q/{mod}.qnt"], out=base + ".typecheck") != 0:
        P_STATE, P_DETAIL = "invalid", base + ".typecheck"
        return
    if Path(base + ".exprs").stat().st_size == 0:
        P_STATE = "noexprs"
        return
    for b in BACKENDS:
        failure = repl_eval(f"{base}.q/{mod}.qnt", mod, base + ".exprs", base + ".want", b, f"{base}.{b}")
        if failure is not None:
            P_STATE, P_DETAIL = "repl-fail", f"{base}.{b}.repl.fail"
            P_REPL_DETAIL = repl_failure_detail(name, failure, P_DETAIL)
            return
    P_STATE = "measured"


def vectors(i: str, d: str, base: str) -> None:
    extra: list[str] = []
    if meta(d, "checked") == "1":
        extra.append("--checked")
    if meta(d, "module"):
        extra += ["--module", P_MOD]
    vq = f"{base}.q/{P_MOD}_vectors.qnt"
    if run([IR, "quint-vectors", *extra, "--seed", "7", "--count", "40", f"{d}/case.odin", "-o", vq],
           out=base + ".vec.gen") != 0:
        broken(i, "quint-vectors failed")
        indent_lines(head(base + ".vec.gen", 5))
        return
    st = run(["quint", "test", "--match", "^vec_", "--main", f"{P_MOD}_vectors", vq], out=base + ".vec.log")
    n = sum(1 for ln in rdlines(vq) if ln.startswith("  run vec_"))
    if st == 0 and grep_q(rf"^ +{n} passing", base + ".vec.log"):
        pass_(i, f"IR evaluator equals Quint on {n} generated vectors (quint test exit 0)")
    else:
        defect(i, f"IR evaluator and generated Quint disagree (quint test exit {st}, {n} vectors)")
        sel = [ln for ln in rdlines(base + ".vec.log") if re.search(r"failing|passing|^ +[0-9]+\) ", ln)]
        indent_lines(sel[:8])


def fixture(i: str, name: str) -> None:
    global D_N
    d = f"{FXDIR}/{name}"
    base = f"{TMP}/out/{name}"
    if not selected(name):
        return
    kind = "control" if name.startswith("c") else "finding"
    os.makedirs(f"{TMP}/out", exist_ok=True)
    prepare(name, d, base)
    if P_STATE in ("gate-fail", "native-fail", "repl-fail"):
        broken(i, f"{name}: {P_STATE}")
        indent_lines(P_REPL_DETAIL if P_STATE == "repl-fail" else head(P_DETAIL, 8))
        return
    if P_STATE == "rejected":
        if kind == "control":
            defect(i, f"positive control {name} is rejected")
            indent_lines(head(P_DETAIL, 4))
        else:
            first = head(P_DETAIL, 1)
            pass_(i, f"{name}: now rejected: {first[0] if first else ''}")
            indent_lines(rdlines(P_DETAIL)[1:8])
        return
    if P_STATE == "invalid":
        defect(i, f"{name}: extraction succeeds (exit 0) but quint typecheck rejects the generated module")
        errs = sorted({ln for ln in rdlines(P_DETAIL) if "Error [" in ln})
        indent_lines([ln[:220] for ln in errs[:4]])
        return
    if P_STATE == "noexprs":
        pass_(i, f"{name}: generated module typechecks")
        return
    bad = ""
    total = 0
    for b in BACKENDS:
        compare(base, b)
        if D_N > 0:
            bad += f" {b}:{D_N}"
            total += D_N
    lines = nlines(base + ".exprs")
    if total == 0:
        pass_(i, f"{name}: Quint ({', '.join(BACKENDS)}) equals native Odin on {P_NATIVE} calls, "
                 f"documented faults on {lines - P_NATIVE}")
    else:
        # a diverging line marked `ctl` means the harness or a control is wrong
        found = False
        rust = rdlines(base + ".rust")
        for k, ln in enumerate(rdlines(base + ".tsv")):
            f = (ln + "\t" + (rust[k] if k < len(rust) else "")).split("\t")
            if len(f) > 3 and f[2] == "ctl" and f[1] != f[3]:
                found = True
                break
        if found:
            broken(i, f"{name}: a control call inside the fixture diverges")
        else:
            defect(i, f"{name}: generated Quint differs from native Odin on{bad} of {lines} calls")
        indent_lines([ln[:260] for ln in rdlines(base + ".rust.diff")[:12]])
        if "typescript" in BACKENDS and Path(base + ".rust.diff").stat().st_size == 0:
            indent_lines([ln[:260] for ln in rdlines(base + ".typescript.diff")[:12]])
    if kind == "control" or meta(d, "vectors") == "1":
        vectors(i + ".vec", d, base)


def rejected(i: str, name: str, mn: int, *codes: str) -> None:
    d = f"{FXDIR}/{name}"
    base = f"{TMP}/out/{name}"
    if not selected(name):
        return
    os.makedirs(f"{TMP}/out", exist_ok=True)
    prepare(name, d, base)
    if P_STATE in ("gate-fail", "native-fail"):
        broken(i, f"{name}: {P_STATE}")
        indent_lines(head(P_DETAIL, 5))
        return
    if P_STATE != "rejected":
        defect(i, f"{name}: expected a rejection ({' '.join(codes)}), got state '{P_STATE}'")
        if P_STATE == "repl-fail":
            indent_lines(P_REPL_DETAIL)
        return
    det = rdlines(P_DETAIL)
    n = sum(1 for ln in det if "error[" in ln)
    missing = "".join(f" {c}" for c in codes if not grep_q(re.escape(f"error[{c}]"), P_DETAIL))
    if missing or n < mn:
        defect(i, f"{name}: rejected, but with {n} diagnostics (want >= {mn}) and without{missing}")
        indent_lines(det[:6])
    elif Path(f"{base}.q/{P_MOD}.qnt").exists():
        defect(i, f"{name}: rejected but a Quint file was written")
    else:
        pass_(i, f"{name}: rejected with {n} diagnostics including {' '.join(codes)}")


def quint_run(i: str, name: str, want: str, expr: str = "") -> None:
    base = f"{TMP}/out/{name}"
    d = f"{TMP}/out/{name}.run.{i}"
    if not selected(name):
        return
    if not Path(f"{base}.q/fx.qnt").exists():
        broken(i, f"{name} was not measured")
        return
    os.makedirs(d, exist_ok=True)
    Path(f"{d}/driver.qnt").write_bytes(Path(f"{FXDIR}/{name}/driver.qnt").read_bytes())
    src = rd(f"{base}.q/fx.qnt")
    if expr:
        new = sed_s(expr, src)
        Path(f"{d}/fx.qnt").write_text(new, encoding="utf-8")
        if new == src:
            broken(i, f"edit '{expr}' does not apply")
            return
    else:
        Path(f"{d}/fx.qnt").write_text(src, encoding="utf-8")
    for b in BACKENDS:
        st = run(["quint", "run", f"{d}/driver.qnt", "--main", "driver", "--invariant", "in_range",
                  "--max-steps", "30", "--max-samples", "300", "--seed", "0x2a", "--backend", b],
                 out=f"{d}/{b}.log")
        got = "ok"
        if grep_q(r"^\[violation\]", f"{d}/{b}.log"):
            got = "violation"
        if not grep_q(r"^\[ok\]", f"{d}/{b}.log") and got != "violation":
            got = "unknown"
        if st == 0 and got == "ok" and want == "ok":
            pass_(f"{i}.{b}", "quint run: 300 samples x 30 steps of twice() keep every field in its Odin range, no fault (exit 0)")
        elif st != 0 and got == "violation" and want == "violation":
            pass_(f"{i}.{b}", f"quint run finds the violation after the edit '{expr}' (exit {st})")
        elif want == "ok" and got == "violation":
            defect(f"{i}.{b}", f"quint run: the generated module leaves the Odin value ranges (exit {st})")
            sel = [ln for ln in rdlines(f"{d}/{b}.log") if re.search(r"violation|State|s:|faults:", ln)]
            indent_lines(sel[:6])
        else:
            broken(f"{i}.{b}", f"quint run exit {st}, wanted {want}")
            indent_lines(rdlines(f"{d}/{b}.log")[-5:])


def tooling() -> None:
    if not selected("tooling"):
        return
    d = f"{TMP}/tool"
    src = f"{FXDIR}/c03_state/case.odin"
    os.makedirs(d + "/src", exist_ok=True)
    run([IR, "extract-quint", src, "-o", f"{d}/a.qnt"], out=f"{d}/a.log")
    run([IR, "extract-quint", src, "-o", f"{d}/b.qnt"], out=f"{d}/b.log")
    run([IR, "extract-quint", src], out=f"{d}/c.qnt", err=f"{d}/c.log")
    if (Path(f"{d}/a.qnt").exists() and Path(f"{d}/a.qnt").stat().st_size > 0
            and same_file(f"{d}/a.qnt", f"{d}/b.qnt") and same_file(f"{d}/a.qnt", f"{d}/c.qnt")):
        size = Path(f"{d}/a.qnt").stat().st_size
        pass_("T1", f"three extractions of c03_state are byte-identical ({size} bytes; -o and stdout)")
    else:
        defect("T1", "extraction is not deterministic")
    st = run([IR, "check-quint", src, f"{d}/a.qnt"], out=f"{d}/t2.log")
    if st == 0:
        pass_("T2", "check-quint accepts the fresh extraction (exit 0)")
    else:
        defect("T2", f"check-quint rejects a fresh extraction (exit {st})")
        indent_lines(head(f"{d}/t2.log", 2))
    a = rd(f"{d}/a.qnt")
    trunc = sed_s("s/pure def wrap_modulo(/pure def  wrap_modulo(/", a)
    Path(f"{d}/truncated.qnt").write_text(trunc, encoding="utf-8")
    if trunc == a:
        broken("T3", "the one-space edit did not apply")
    else:
        st = run([IR, "check-quint", src, f"{d}/truncated.qnt"], out=f"{d}/t3.log")
        if st == 1 and grep_q("edited by hand", f"{d}/t3.log"):
            pass_("T3", "check-quint reports an edited body (exit 1)")
        else:
            defect("T3", f"check-quint exit {st} on an edited body")
            indent_lines(head(f"{d}/t3.log", 2))
    Path(f"{d}/src/case.odin").write_bytes(Path(src).read_bytes())
    run([IR, "extract-quint", f"{d}/src/case.odin", "-o", f"{d}/src.qnt"], out=f"{d}/t4a.log")
    with open(f"{d}/src/case.odin", "a", encoding="utf-8") as f:
        f.write("// trailing comment\n")
    st = run([IR, "check-quint", f"{d}/src/case.odin", f"{d}/src.qnt"], out=f"{d}/t4.log")
    if st == 1 and grep_q("stale", f"{d}/t4.log"):
        pass_("T4", "check-quint reports a stale extraction after a source change (exit 1)")
    else:
        defect("T4", f"check-quint exit {st} after a source change")
        indent_lines(head(f"{d}/t4.log", 2))
    # the same unchanged file under another spelling of its path
    st = run([IR, "check-quint", f"{ROOT}/{src}", f"{d}/a.qnt"], out=f"{d}/t5.log")
    if st == 0:
        pass_("F10", "check-quint accepts the unchanged source under an absolute path")
    else:
        defect("F10", f"check-quint: unchanged source, other spelling of the same path: exit {st}")
        indent_lines([ln.replace(f"{ROOT}/", "") for ln in head(f"{d}/t5.log", 2)])
    # a two-file package and the gate controller example (read only)
    for p in ("tests/ir_corpus/valid/pkg_two_files", "examples/gate_controller"):
        name = os.path.basename(p)
        os.makedirs(f"{d}/{name}", exist_ok=True)
        ok = (run([IR, "extract-quint", "--module", "pkgx", p, "-o", f"{d}/{name}/pkgx.qnt"], out=f"{d}/{name}/x.log") == 0
              and run([IR, "extract-quint", "--module", "pkgx", p, "-o", f"{d}/{name}/again.qnt"]) == 0
              and same_file(f"{d}/{name}/pkgx.qnt", f"{d}/{name}/again.qnt")
              and run(["quint", "typecheck", f"{d}/{name}/pkgx.qnt"], out=f"{d}/{name}/tc.log") == 0)
        if ok:
            pass_(f"T6.{name}", f"directory package {p}: deterministic extraction, quint typecheck exit 0")
        else:
            defect(f"T6.{name}", f"directory package {p}: extraction or typecheck failed")
            files = [f"{d}/{name}/x.log", f"{d}/{name}/tc.log"]
            existing = [f for f in files if Path(f).exists()]
            for k, f in enumerate(existing):
                if len(existing) > 1:
                    if k:
                        indent_lines([""])
                    indent_lines([f"==> {f} <=="])
                indent_lines(rdlines(f)[-4:])


def sensitivity(i: str, name: str, expr: str) -> None:
    global D_N
    base = f"{TMP}/out/{name}"
    sb = f"{TMP}/out/{name}.sens.{i}"
    if not selected(name):
        return
    if not Path(f"{base}.q/fx.qnt").exists():
        broken(i, f"{name} was not measured")
        return
    os.makedirs(sb + ".q", exist_ok=True)
    src = rd(f"{base}.q/fx.qnt")
    new = sed_s(expr, src)
    Path(f"{sb}.q/fx.qnt").write_text(new, encoding="utf-8")
    if new == src:
        broken(i, f"edit '{expr}' does not apply to the generated Quint")
        return
    # tuple level only: same inputs and expectations as the unedited module
    inp = f"{base}.rust.batch.in"
    expected = f"{base}.rust.batch.want"
    try:
        lines = submitted_lines(inp)
        want = Path(expected).read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError as exc:
        broken(i, f"{name}: sensitivity inputs unavailable, status=unavailable: {exc}")
        return
    if not lines or lines != len(want):
        broken(i, f"{name}: sensitivity needs equal nonzero counts, status=unavailable: "
               f"{inp} has {lines} lines, {expected} has {len(want)}")
        return
    out = f"{sb}.got"
    result = repl_raw(f"{sb}.q/fx.qnt", "fx", inp, "rust", out, phase="sensitivity")
    if result.reasons:
        broken(i, f"{name}: edit '{expr}': repl-fail")
        indent_lines(repl_failure_detail(name, result, f"{sb}.repl.fail"))
        return
    D_N = sum(1 for wanted, actual in zip(want, result.answers) if _nows(wanted) != _nows(actual))
    if D_N == lines:
        broken(i, f"edit '{expr}': the REPL did not answer every tuple, or every tuple differs")
    elif D_N > 0:
        pass_(i, f"detector sees the edit '{expr}' of the generated Quint ({D_N} of {lines} call tuples differ)")
    else:
        broken(i, f"edit '{expr}' of the generated Quint went unnoticed")


def mutants(i: str, name: str) -> None:
    global BACKENDS
    if not selected(name):
        return
    changed = 0
    count = 0
    n = 0
    saved = BACKENDS
    BACKENDS = ["rust"]
    try:
        for expr in rdlines(f"{FXDIR}/{name}/mutations.sed"):
            if not expr:
                continue
            n += 1
            d = f"{TMP}/mut/{name}.{n}"
            base = f"{TMP}/out/{name}.m{n}"
            os.makedirs(d, exist_ok=True)
            Path(f"{d}/native.odin").write_bytes(Path(f"{FXDIR}/{name}/native.odin").read_bytes())
            if Path(f"{FXDIR}/{name}/meta").exists():
                Path(f"{d}/meta").write_bytes(Path(f"{FXDIR}/{name}/meta").read_bytes())
            orig = rd(f"{FXDIR}/{name}/case.odin")
            mut = sed_s(expr, orig)
            Path(f"{d}/case.odin").write_text(mut, encoding="utf-8")
            if mut == orig:
                broken(f"{i}.{n}", f"mutation '{expr}' does not apply to {name}")
                continue
            os.makedirs(f"{TMP}/out", exist_ok=True)
            prepare(name, d, base)
            if P_STATE in ("gate-fail", "native-fail"):
                skip(f"{i}.{n}", f"mutant '{expr}': {P_STATE}")
                continue
            if P_STATE == "rejected":
                skip(f"{i}.{n}", f"mutant '{expr}' is outside the fragment")
                continue
            if P_STATE == "invalid":
                defect(f"{i}.{n}", f"mutant '{expr}': generated Quint does not typecheck")
                continue
            if P_STATE == "repl-fail":
                broken(f"{i}.{n}", f"mutant '{expr}': REPL failed")
                indent_lines(P_REPL_DETAIL)
                continue
            compare(base, "rust")
            killed = "native output unchanged"
            if not same_file(base + ".want", f"{TMP}/out/{name}.want"):
                killed = "native output changed"
                changed += 1
            count += 1
            if D_N == 0:
                pass_(f"{i}.{n}", f"mutant '{expr}': Quint follows native Odin ({killed})")
            else:
                defect(f"{i}.{n}", f"mutant '{expr}': Quint differs from native Odin on {D_N} calls")
                indent_lines(rdlines(base + ".rust.diff")[:6])
    finally:
        BACKENDS = saved
    if count > 0 and changed == 0:
        broken(i, f"no mutant of {name} changes the native output")


def main() -> None:
    emit(f"fable-quint adversarial suite (python port); run directory {TMP}")
    ov = capture(["odin", "version"]).splitlines()
    emit(f"odin {ov[0] if ov else ''}; quint {capture(['quint', '--version']).strip()}")

    section("private build of ir/cmd")
    if run(["odin", "build", "ir/cmd", f"-out:{IR}", "-o:minimal", *FLAGS], out=f"{TMP}/build.log") == 0:
        pass_("P0", f"raven-ir built from the production ir package into {IR}")
    else:
        broken("P0", "cannot build ir/cmd")
        indent_lines(head(f"{TMP}/build.log", 20))
        return

    section("positive controls: native Odin vs generated Quint, then IR evaluator vs Quint")
    fixture("C1", "c01_arith")
    fixture("C2", "c02_control")
    fixture("C3", "c03_state")
    fixture("C4", "c04_faults")
    fixture("C5", "c05_checked_default")

    section("detector sensitivity (edits of the generated Quint must be noticed)")
    sensitivity("S1", "c01_arith", "s|else a / b$|else a / b + 1|")
    sensitivity("S2", "c01_arith", "s|floor_div(a, 2^shift_amount(n))|a / 2^shift_amount(n)|")

    section("quint run: independent range invariant over the generated state machine")
    quint_run("RN1", "c03_state", "ok")
    quint_run("RN2", "c03_state", "violation", "s|pure def wrap_i32(x: int): int = .*|pure def wrap_i32(x: int): int = x|")

    section("source mutants of the controls (Quint must follow native Odin)")
    mutants("M2", "c02_control")
    mutants("M3", "c03_state")

    section("edge controls: renaming, declaration order, enums (agreement or a loud rejection)")
    fixture("E1", "q04_helper_shadow")
    fixture("E2", "q08_type_order")
    fixture("E3", "q15_nullary")
    fixture("E4", "q16_lowercase_types")
    fixture("E5", "q17_reserved_names")
    fixture("E6", "q18_struct_eq")
    fixture("E7", "q22_module_clash")
    fixture("E8", "q24_enum_edges")

    section("findings (DEFECT while present; PASS once fixed or rejected loudly)")
    fixture("F1", "q26_param_capture")
    fixture("F2", "q19_rollback")
    fixture("F3", "q05_param_rename")
    fixture("F4", "q03_builtin_names")
    fixture("F5", "q01_single_member_enum")
    fixture("F6", "q10_type_ctor_clash")
    fixture("F7", "q09_unicode")
    fixture("F8", "q02_module_keyword")
    fixture("F9", "q25_module_option")

    section("valid Odin outside the fragment is rejected before the emitter")
    rejected("R1", "q06_minmax3", 3, "E_ARITY")
    rejected("R2", "q07_enum_cast", 3, "E_UNKNOWN_CALL")
    rejected("R3", "q11_calls", 1, "E_UNSUPPORTED_SYNTAX")
    rejected("R4", "q12_assign_forms", 4, "E_UNSUPPORTED_SYNTAX")
    rejected("R5", "q13_named_result", 3, "E_UNSUPPORTED_SYNTAX")
    rejected("R6", "q14_switch_forms", 5, "E_UNSUPPORTED_SYNTAX", "E_TYPE_MISMATCH")
    rejected("R7", "q20_operators", 5, "E_UNSUPPORTED_SYNTAX", "E_TYPE_MISMATCH", "E_STRING")
    rejected("R8", "q21_update_forms", 4, "E_STATE_CALL_POSITION")
    rejected("R9", "q23_empty", 3, "E_TYPE_MISMATCH")
    rejected("R10", "q27_dead_branches", 3, "E_TYPE_MISMATCH", "E_UNKNOWN_CALL")
    rejected("R11", "q28_enum_reject", 2, "E_ENUM_DUPLICATE", "E_ENUM_ZERO")

    section("tooling: determinism, check-quint, directory packages")
    tooling()
    emit()
    emit(f"finished (t+{secs()}s)")


def finish() -> int:
    for nm, s in (("pass", PASS_IDS), ("defect", DEFECT_IDS), ("broken", BROKEN_IDS), ("skip", SKIP_IDS)):
        Path(f"{TMP}/{nm}.ids").write_text("".join(x + "\n" for x in sorted(s)), encoding="utf-8")
    status = 0
    if DEFECT_IDS:
        status = 1
    if BROKEN_IDS:
        status = 2
    emit()
    emit(f"summary: {len(PASS_IDS)} pass, {len(DEFECT_IDS)} defect, {len(BROKEN_IDS)} broken, {len(SKIP_IDS)} skip")
    if DEFECT_IDS:
        emit("defects: " + " ".join(sorted(DEFECT_IDS)) + " ")
    if BROKEN_IDS:
        emit("broken: " + " ".join(sorted(BROKEN_IDS)) + " ")
    return status


if __name__ == "__main__":
    main()
    code = finish()
    _logf.close()
    code = _scratch.finish(code)
    print(f"exit status: {code}")
    sys.exit(code)
