"""Adversarial regression suite for the Odin -> Lean extractor (ir/emit_lean.odin).

Findings:
impl-plans/fable-lean.md

  mise exec -- python tests/adversarial/lean/run.py            # everything
  mise exec -- python tests/adversarial/lean/run.py l02 c03    # fixtures by name prefix
  mise exec -- python tests/adversarial/lean/run.py GROUP...   # whole groups:
      controls   native Odin vs extracted Lean, IR evaluator vectors
      sens       edits of the generated Lean that the comparison must see
      mutants    Odin mutants of the controls, re-extracted
      findings   the defects of impl-plans/fable-lean.md
      rejected   valid Odin outside the fragment
      tooling    determinism, check-lean, stale .olean in `raven-lean prove`
      proofs     proofs/GateControllerProofs.lean against re-extracted mutants

Method per fixture (tests/adversarial/lean/fixtures/<name>/):
  1. `odin check case.odin -file -no-entry-point`
  2. native build (-o:none) of case.odin + native.odin; it prints per call
        name(args) TAB { fault: false, ret: R [, st: S] }
  3. `raven-ir extract-lean case.odin` with a raven-ir built for this run
  4. real `lean -DwarningAsError=true` compiles the extraction
  5. q2l.py writes one Lean check per call; Lean reports every differing call
  6. `raven-ir lean-vectors` + Lean: IR reference evaluator vs extraction
documented.tsv holds calls whose native behaviour is a trap (documented fault
semantics, ir/eval.odin). A third column `ctl` marks a call that must agree even
in a finding fixture.

Writes only under a fresh .raven/fable_lean_py_XXXXXX (holds run.log and
every generated file). Never touches .raven/raven-ir, .raven/olean, proofs/ or
production sources. No network.

Result lines:
  PASS    <id>  control agrees / former defect fixed or now rejected loudly
  DEFECT  <id>  generated Lean is invalid or computes something else than native
                Odin, or a gate accepts what it must refuse (exit 1)
  BROKEN  <id>  the harness could not measure (suite exits 2)
  SKIP    <id>  mutant that is not valid Odin / outside the fragment

A per-command timeout (RAVEN_LEAN_CMD_TIMEOUT, default
900 s, status 124).
"""
from __future__ import annotations

import hashlib
import itertools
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
import time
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
HERE = "tests/adversarial/lean"
FXDIR = HERE + "/fixtures"
FLAGS = ["-custom-attribute:raven_checked,raven_wrap"]
CMD_TIMEOUT = int(os.environ.get("RAVEN_LEAN_CMD_TIMEOUT", "900"))
(ROOT / ".raven").mkdir(exist_ok=True)
TMP = os.path.relpath((_scratch := Scratch(ROOT / ".raven", "fable_lean_py_")).path, ROOT)
LOG = TMP + "/run.log"
IR = TMP + "/raven-ir"
START = time.monotonic()
PWD = str(ROOT)

# The Lean distribution provides the pinned tools without changing the system linker.
ENV = dict(os.environ)
try:
    _w = subprocess.run(["mise", "where", "github:leanprover/lean4"], capture_output=True,
                        text=True, timeout=60)
except (OSError, subprocess.TimeoutExpired):
    pass
else:
    if _w.returncode == 0:
        _lean_path.pin_lean_path(ENV, _w.stdout.strip(), ROOT)

PASS_IDS: list[str] = []
DEFECT_IDS: list[str] = []
BROKEN_IDS: list[str] = []
SKIP_IDS: list[str] = []
_logf = open(LOG, "w", encoding="utf-8", errors="surrogateescape")
FILTERS: list[str] = sys.argv[1:]
GROUP = ""
GROUPS = {"controls", "sens", "mutants", "findings", "rejected", "tooling", "proofs"}

# set by prepare()/compare()
P_STATE = ""
P_DETAIL = ""
P_NATIVE = 0
P_NS = ""
D_N = 0


def emit(text: str = "") -> None:
    print(text, flush=True)
    _logf.write(text + "\n")
    _logf.flush()


def secs() -> int:
    return int(time.monotonic() - START)


def _rec(kind: str, ids: list[str], i: str, msg: str) -> None:
    emit(f"{kind}{i}: {msg}")
    ids.append(i)


def pass_(i, msg): _rec("PASS    ", PASS_IDS, i, msg)
def defect(i, msg): _rec("DEFECT  ", DEFECT_IDS, i, msg)
def broken(i, msg): _rec("BROKEN  ", BROKEN_IDS, i, msg)
def skip(i, msg): _rec("SKIP    ", SKIP_IDS, i, msg)


def section(title: str) -> None:
    emit()
    emit(f"== {title} == (t+{secs()}s)")


def indent_lines(lines) -> None:
    for ln in lines:
        emit("        | " + ln)


def indent_text(text: str) -> None:
    indent_lines(split_lines(text))


# ------------------------------------------------------------------ io helpers

def split_lines(text: str) -> list[str]:
    """Lines as a line-oriented tool sees them (only \\n separates)."""
    if not text:
        return []
    parts = text.split("\n")
    if parts[-1] == "":
        parts.pop()
    return parts


def rd(path) -> str:
    try:
        return Path(path).read_bytes().decode("utf-8", errors="surrogateescape")
    except OSError:
        return ""


def rdlines(path) -> list[str]:
    return split_lines(rd(path))


def wtext(path, text: str) -> None:
    Path(path).write_bytes(text.encode("utf-8", errors="surrogateescape"))


def wr(path, lines) -> None:
    wtext(path, "".join(ln + "\n" for ln in lines))


def nlines(path) -> int:
    try:
        return Path(path).read_bytes().count(b"\n")
    except OSError:
        return 0


def nonempty(path) -> bool:
    try:
        return Path(path).stat().st_size > 0
    except OSError:
        return False


def same_file(a, b) -> bool:
    try:
        return Path(a).read_bytes() == Path(b).read_bytes()
    except OSError:
        return False


def head(path, n: int) -> list[str]:
    return rdlines(path)[:n]


def cut(s: str, n: int) -> str:
    return s[:n]


def meta(d: str, key: str) -> str:
    for ln in rdlines(f"{d}/meta"):
        if ln.startswith(key + "="):
            return ln[len(key) + 1:]
    return ""


def grep_count(pattern: str, path_or_lines) -> int:
    lines = rdlines(path_or_lines) if isinstance(path_or_lines, (str, Path)) else path_or_lines
    rx = re.compile(pattern)
    return sum(1 for ln in lines if rx.search(ln))


def run(argv, out=None, err=None, stdin=None, env=None) -> int:
    """Run argv (never a shell). out: file receiving stdout and stderr (stderr goes
    to err when given); out=None discards output. Returns the exit status
    (124: timeout, 127: cannot execute)."""
    fo = open(out, "wb") if out else subprocess.DEVNULL
    fe = subprocess.STDOUT if out else subprocess.DEVNULL
    if err:
        fe = open(err, "wb")
    fi = open(stdin, "rb") if stdin else subprocess.DEVNULL
    try:
        r = subprocess.run(argv, stdout=fo, stderr=fe, stdin=fi, env=env or ENV,
                           timeout=CMD_TIMEOUT)
        return r.returncode
    except subprocess.TimeoutExpired:
        return 124
    except OSError as e:
        if out:
            fo.write(f"cannot run {argv[0]}: {e}\n".encode())
        return 127
    finally:
        for f in (fo, fe, fi):
            if hasattr(f, "close"):
                f.close()


def capture(argv) -> str:
    try:
        r = subprocess.run(argv, capture_output=True, env=ENV, timeout=CMD_TIMEOUT)
        return (r.stdout + r.stderr).decode("utf-8", errors="surrogateescape")
    except (OSError, subprocess.TimeoutExpired):
        return ""


def lean_env(path: str) -> dict:
    e = dict(ENV)
    e["LEAN_PATH"] = path
    return e


def leanc(olean: str, src: str, log: str) -> int:
    """compile with warnings as errors"""
    return run(["lean", "-DwarningAsError=true", f"--root={os.path.dirname(src)}", "-o", olean, src], out=log)


# ------------------------------------------------------------------ line replacements

_UNSUPPORTED_BRE = set("(){}|+?123456789<>wWbB")


def _bre_to_py(pat: str) -> str:
    out = []
    i, n = 0, len(pat)
    while i < n:
        c = pat[i]
        if c == "\\" and i + 1 < n:
            d = pat[i + 1]
            if d in "(){}|+?123456789":
                raise ValueError(f"unsupported BRE escape \\{d} in {pat!r}")
            out.append(re.escape(d))
            i += 2
            continue
        if c == "[":
            j = i + 1
            if j < n and pat[j] == "^":
                j += 1
            if j < n and pat[j] == "]":
                j += 1
            while j < n and pat[j] != "]":
                j += 1
            out.append(pat[i:j + 1])
            i = j + 1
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
    assert expr.startswith("s") and len(expr) > 1, expr
    delim = expr[1]
    parts: list[str] = []
    cur: list[str] = []
    i = 2
    while i < len(expr):
        c = expr[i]
        if c == "\\" and i + 1 < len(expr):
            cur.append(expr[i:i + 2])
            i += 2
            continue
        if c == delim:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(c)
        i += 1
    parts.append("".join(cur))
    assert len(parts) >= 3, expr
    return delim, parts[0], parts[1], parts[2]


def sed_s(expr: str, text: str) -> str:
    """One `s/pat/repl/[g]` over every line of text (POSIX BRE subset)."""
    delim, pat, repl, flags = _split_s(expr)
    rx = re.compile(_bre_to_py(pat))

    def expand(m):
        r = []
        i = 0
        while i < len(repl):
            c = repl[i]
            if c == "\\" and i + 1 < len(repl):
                d = repl[i + 1]
                r.append("\n" if d == "n" else d)
                i += 2
                continue
            r.append(m.group(0) if c == "&" else c)
            i += 1
        return "".join(r)

    count = 0 if "g" in flags else 1
    out = []
    for line in re.findall(r"[^\n]*\n|[^\n]+", text):
        nl = "\n" if line.endswith("\n") else ""
        body = line[: len(line) - len(nl)]
        out.append(rx.sub(expand, body, count=count) + nl)
    return "".join(out)


# ------------------------------------------------------------------ measuring

def evaluate(odir: str, tsv: str, ns: str, out: str) -> bool:
    """Real Lean evaluates every call of TSV against ODIR/Extracted.olean.
    OUT.got: one line per call: `=` when equal, else Lean's value or error."""
    if run([sys.executable, HERE + "/q2l.py", ns], out=out + ".check.lean",
           err=out + ".check.err", stdin=tsv) != 0:
        return False
    n = nlines(tsv)
    with open(out + ".check.lean", "ab") as f:
        f.write(f'#eval IO.println "CHECKED {n}"\n'.encode())
    hdr = next((k for k, ln in enumerate(rdlines(out + ".check.lean"), 1)
                if ln.startswith("-- END OF HEADER")), None)
    run(["lean", out + ".check.lean"], out=out + ".check.out", env=lean_env(odir))
    outlines = rdlines(out + ".check.out")
    if f"CHECKED {n}" not in outlines or hdr is None:
        return False
    got = ["="] * n
    diff_rx = re.compile(r"^DIFF\t(\d+)\t(.*)$")
    err_rx = re.compile(r"^[^:]*:(\d+):\d+: error: (.*)$")
    for ln in outlines:
        m = diff_rx.match(ln)
        if m:
            k = int(m.group(1))
            if not 1 <= k <= n:
                with open(out + ".check.err", "a", encoding="utf-8", errors="surrogateescape") as f:
                    f.write(f"DIFF outside the checks: {ln}\n")
                return False
            got[k - 1] = m.group(2)
            continue
        m = err_rx.match(ln)
        if m:
            i = int(m.group(1)) - hdr
            if i < 1 or i > n:
                with open(out + ".check.err", "a", encoding="utf-8", errors="surrogateescape") as f:
                    f.write(f"error outside the checks: {ln}\n")
                return False
            got[i - 1] = "lean error: " + m.group(2)
    wr(out + ".got", got)
    return True


def compare(base: str) -> None:
    """Sets D_N, writes BASE.diff."""
    global D_N
    exprs, want, got = (rdlines(f"{base}.{k}") for k in ("exprs", "want", "got"))
    out = []
    for nr, row in enumerate(itertools.zip_longest(exprs, want, got, fillvalue=""), 1):
        f = "\t".join(row).split("\t")
        if f[2] != "=":
            out.append(f[0])
            out.append(f"        {'native:    ' if nr <= P_NATIVE else 'documented:'} {f[1]}")
            out.append(f"        lean:       {f[2]}")
    wr(base + ".diff", out)
    D_N = sum(1 for ln in out if ln.startswith("        lean:"))


def prepare(name: str, d: str, base: str) -> None:
    """gate, native, extract, compile, evaluate.
    P_STATE: gate-fail | native-fail | rejected | invalid | check-fail | measured | noexprs"""
    global P_STATE, P_DETAIL, P_NATIVE, P_NS
    P_STATE = P_DETAIL = P_NS = ""
    P_NATIVE = 0
    extra: list[str] = []
    if meta(d, "checked") == "1":
        extra.append("--checked")
    if meta(d, "module"):
        extra += ["--module", meta(d, "module")]
    if run(["odin", "check", f"{d}/case.odin", "-file", "-no-entry-point", *FLAGS], out=base + ".gate") != 0:
        P_STATE, P_DETAIL = "gate-fail", base + ".gate"
        return
    wtext(base + ".tsv", "")
    if Path(d, "native.odin").is_file():
        if run(["odin", "build", d, f"-out:{base}.bin", "-o:none", *FLAGS], out=base + ".build") != 0:
            P_STATE, P_DETAIL = "native-fail", base + ".build"
            return
        if run([base + ".bin"], out=base + ".tsv", err=base + ".native.err") != 0:
            P_STATE, P_DETAIL = "native-fail", base + ".native.err"
            return
    tsv_lines = rdlines(base + ".tsv")
    P_NATIVE = nlines(base + ".tsv")
    if Path(d, "documented.tsv").is_file():
        tsv_lines += [ln for ln in rdlines(f"{d}/documented.tsv") if not ln.startswith("#")]
    wr(base + ".tsv", tsv_lines)
    cols = [ln.split("\t") for ln in tsv_lines]
    wr(base + ".exprs", [c[0] for c in cols])
    wr(base + ".want", [(c[1] if len(c) > 1 else tsv_lines[k]).rstrip(" \t\r\n\f\v")
                        for k, c in enumerate(cols)])
    shutil.rmtree(base + ".l", ignore_errors=True)
    os.makedirs(base + ".l")
    if run([IR, "extract-lean", *extra, f"{d}/case.odin", "-o", base + ".l/Extracted.lean"],
           out=base + ".extract") != 0:
        P_STATE, P_DETAIL = "rejected", base + ".extract"
        return
    if leanc(base + ".l/Extracted.olean", base + ".l/Extracted.lean", base + ".lean.log") != 0:
        P_STATE, P_DETAIL = "invalid", base + ".lean.log"
        return
    P_NS = namespace_of(base + ".l/Extracted.lean")
    if not nonempty(base + ".exprs"):
        P_STATE = "noexprs"
        return
    if not evaluate(base + ".l", base + ".tsv", P_NS, base):
        P_STATE, P_DETAIL = "check-fail", base + ".check.out"
        if nonempty(base + ".check.err"):
            P_DETAIL = base + ".check.err"
        return
    P_STATE = "measured"


def namespace_of(lean_file: str) -> str:
    for ln in rdlines(lean_file):
        if ln.startswith("namespace "):
            return ln[len("namespace "):]
    return ""


def selected(name: str) -> bool:
    if not FILTERS:
        return True
    for f in FILTERS:
        if f == GROUP:
            return True
        if f in GROUPS:
            continue
        if GROUP in ("sens", "mutants"):
            continue   # these groups are selected by name only
        if name.startswith(f):
            return True
    return False


def vectors(i: str, d: str, base: str) -> None:
    """IR reference evaluator vs Lean on generated vectors."""
    extra: list[str] = []
    if meta(d, "checked") == "1":
        extra.append("--checked")
    if meta(d, "module"):
        extra += ["--module", meta(d, "module")]
    if run([IR, "lean-vectors", *extra, "--import", "Extracted", "--seed", "7", "--count", "40",
            f"{d}/case.odin", "-o", base + ".vectors.lean"], out=base + ".vec.gen") != 0:
        broken(i, "lean-vectors failed")
        indent_lines(head(base + ".vec.gen", 5))
        return
    st = run(["lean", base + ".vectors.lean"], out=base + ".vec.log", env=lean_env(base + ".l"))
    vl = rdlines(base + ".vectors.lean")
    n = sum(1 for ln in vl if ln.startswith("#guard"))
    nnone = sum(1 for ln in vl if "isNone" in ln)
    if st == 0 and n > 0:
        pass_(i, f"IR evaluator equals the Lean extraction on {n} generated vectors, {nnone} of them faults (lean exit 0)")
    else:
        defect(i, f"IR evaluator and generated Lean disagree (lean exit {st}, {n} vectors)")
        indent_lines([cut(ln, 220) for ln in [x for x in rdlines(base + ".vec.log") if "error" in x][:6]])


def fixture(i: str, name: str) -> None:
    """a control must agree; a finding is a DEFECT while it differs."""
    d = f"{FXDIR}/{name}"
    base = f"{TMP}/out/{name}"
    kind = "control" if name.startswith("c") else "finding"
    if not selected(name):
        return
    os.makedirs(f"{TMP}/out", exist_ok=True)
    prepare(name, d, base)
    if P_STATE in ("gate-fail", "native-fail", "check-fail"):
        broken(i, f"{name}: {P_STATE}")
        indent_lines(head(P_DETAIL, 8))
        return
    if P_STATE == "rejected":
        if kind == "control":
            defect(i, f"positive control {name} is rejected")
            indent_lines(head(P_DETAIL, 4))
        else:
            first = (head(P_DETAIL, 1) or [""])[0]
            pass_(i, f"{name}: now rejected: {first}")
            indent_lines(rdlines(P_DETAIL)[1:8])
        return
    if P_STATE == "invalid":
        defect(i, f"{name}: extraction succeeds (exit 0) but Lean rejects the generated file")
        errs = sorted({re.sub(r"^[^:]*/", "", ln, count=1) for ln in rdlines(P_DETAIL) if "error" in ln})
        indent_lines([cut(ln, 220) for ln in errs[:4]])
        return
    if P_STATE == "noexprs":
        pass_(i, f"{name}: generated Lean compiles (warnings are errors)")
        return
    compare(base)
    lines = nlines(base + ".exprs")
    if D_N == 0:
        pass_(i, f"{name}: Lean equals native Odin on {P_NATIVE} calls, documented faults on {lines - P_NATIVE}")
    else:
        # a diverging line marked `ctl` means the harness or a control is wrong
        ctl = False
        for t, g in itertools.zip_longest(rdlines(base + ".tsv"), rdlines(base + ".got"), fillvalue=""):
            f = (t + "\t" + g).split("\t")
            if len(f) > 3 and f[2] == "ctl" and f[3] != "=":
                ctl = True
        if ctl:
            broken(i, f"{name}: a control call inside the fixture diverges")
        else:
            defect(i, f"{name}: generated Lean differs from native Odin on {D_N} of {lines} calls")
        indent_lines([cut(ln, 260) for ln in head(base + ".diff", 12)])
    if kind == "control" or meta(d, "vectors") == "1":
        vectors(i + ".vec", d, base)


def rejected(i: str, name: str, mn: int, *codes: str) -> None:
    """valid Odin outside the fragment must be refused loudly: at least MIN
    diagnostics, every CODE among them, no Lean written."""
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
        return
    text = rd(P_DETAIL)
    n = grep_count(r"error\[", P_DETAIL)
    missing = "".join(" " + c for c in codes if f"error[{c}]" not in text)
    if missing or n < mn:
        defect(i, f"{name}: rejected, but with {n} diagnostics (want >= {mn}) and without{missing}")
        indent_lines(head(P_DETAIL, 6))
    elif Path(base + ".l/Extracted.lean").exists():
        defect(i, f"{name}: rejected but a Lean file was written")
    else:
        pass_(i, f"{name}: rejected with {n} diagnostics including {' '.join(codes)}")


def sensitivity(i: str, name: str, expr: str) -> None:
    """a semantic edit of the generated Lean must be seen by the comparison."""
    base = f"{TMP}/out/{name}"
    sb = f"{TMP}/out/{name}.sens.{i}"
    if not selected(name):
        return
    if not Path(base + ".l/Extracted.lean").is_file():
        broken(i, f"{name} was not measured")
        return
    os.makedirs(sb + ".l", exist_ok=True)
    orig = rd(base + ".l/Extracted.lean")
    new = sed_s(expr, orig)
    wtext(sb + ".l/Extracted.lean", new)
    if new == orig:
        broken(i, f"edit '{expr}' does not apply to the generated Lean")
        return
    if leanc(sb + ".l/Extracted.olean", sb + ".l/Extracted.lean", sb + ".lean.log") != 0:
        broken(i, f"edit '{expr}': the edited Lean does not compile")
        indent_lines(head(sb + ".lean.log", 3))
        return
    if not evaluate(sb + ".l", base + ".tsv", namespace_of(sb + ".l/Extracted.lean"), sb):
        broken(i, f"edit '{expr}': Lean did not evaluate the calls")
        return
    lines = nlines(base + ".tsv")
    dn = sum(1 for ln in rdlines(sb + ".got") if ln != "=")
    if 0 < dn < lines:
        pass_(i, f"detector sees the edit '{expr}' of the generated Lean ({dn} of {lines} calls differ)")
    else:
        broken(i, f"edit '{expr}' of the generated Lean: {dn} of {lines} calls differ")


def mutants(i: str, name: str) -> None:
    """sed mutations of the Odin source; Lean must follow native."""
    if not selected(name):
        return
    n = 0
    changed = 0
    count = 0
    orig = rd(f"{FXDIR}/{name}/case.odin")
    for expr in rdlines(f"{FXDIR}/{name}/mutations.sed"):
        if not expr:
            continue
        n += 1
        d = f"{TMP}/mut/{name}.{n}"
        base = f"{TMP}/out/{name}.m{n}"
        os.makedirs(d, exist_ok=True)
        shutil.copy(f"{FXDIR}/{name}/native.odin", d)
        if Path(f"{FXDIR}/{name}/meta").is_file():
            shutil.copy(f"{FXDIR}/{name}/meta", d)
        mut = sed_s(expr, orig)
        wtext(f"{d}/case.odin", mut)
        if mut == orig:
            broken(f"{i}.{n}", f"mutation '{expr}' does not apply to {name}")
            continue
        prepare(name, d, base)
        if P_STATE in ("gate-fail", "native-fail"):
            skip(f"{i}.{n}", f"mutant '{expr}': {P_STATE}")
            continue
        if P_STATE == "rejected":
            skip(f"{i}.{n}", f"mutant '{expr}' is outside the fragment")
            continue
        if P_STATE == "invalid":
            defect(f"{i}.{n}", f"mutant '{expr}': generated Lean does not compile")
            indent_lines(head(P_DETAIL, 3))
            continue
        if P_STATE == "check-fail":
            broken(f"{i}.{n}", f"mutant '{expr}': Lean did not evaluate the calls")
            continue
        compare(base)
        killed = "native output unchanged"
        if not same_file(base + ".want", f"{TMP}/out/{name}.want"):
            killed = "native output changed"
            changed += 1
        count += 1
        if D_N == 0:
            emit(f"        mutant {n} '{expr}': Lean follows native ({killed})")
        else:
            defect(f"{i}.{n}", f"mutant '{expr}': generated Lean differs from native Odin on {D_N} calls")
            indent_lines([cut(ln, 240) for ln in head(base + ".diff", 6)])
    if count > 0 and not any(x.startswith(i + ".") for x in DEFECT_IDS):
        pass_(i, f"{count} Odin mutants of {name}: re-extracted Lean equals native on every call; {changed} mutants change the native output")
    if not changed > 0:
        broken(i, f"no mutant of {name} changes the native output")


# ------------------------------------------------------------------ sections.py

def axioms(odir: str, mod: str, thms: list[str]) -> tuple[bool, list[str]]:
    """The axioms the theorems depend on (sorted, unique). (False, output) when Lean fails."""
    fd, f = tempfile.mkstemp(prefix="ax.", dir=TMP)
    os.close(fd)
    wr(f + ".lean", [f"import {mod}"] + [f"#print axioms {t}" for t in thms])
    if run(["lean", f + ".lean"], out=f + ".out", env=lean_env(odir)) != 0:
        return False, rdlines(f + ".out")
    names: set[str] = set()
    for m in re.finditer(r"\[[^\]]*\]", rd(f + ".out")):
        for a in re.sub(r"[\[\] ]", "", m.group(0)).split(","):
            names.add(a)
    return True, sorted(names)


def vacuous(i: str, name: str) -> None:
    """the fixture's procedures fault on every input and the extraction says
    nothing. Vacuous.lean proves contradictory "properties"."""
    d = f"{FXDIR}/{name}"
    base = f"{TMP}/out/{name}"
    if not selected(name):
        return
    os.makedirs(f"{TMP}/out", exist_ok=True)
    prepare(name, d, base)
    if P_STATE == "rejected":
        pass_(i, f"{name}: now rejected: {(head(P_DETAIL, 1) or [''])[0]}")
        return
    if P_STATE != "noexprs":
        broken(i, f"{name}: {P_STATE}")
        indent_lines(head(P_DETAIL, 5))
        return
    if nonempty(base + ".extract"):
        pass_(i, f"{name}: the extraction now prints a diagnostic: {cut((head(base + '.extract', 1) or [''])[0], 160)}")
        return
    shutil.copy(f"{d}/Vacuous.lean", base + ".l/Vacuous.lean")
    if run(["lean", "-DwarningAsError=true", f"--root={base}.l", "-o", base + ".l/Vacuous.olean", base + ".l/Vacuous.lean"],
           out=base + ".vacuous.log", env=lean_env(base + ".l")) != 0:
        broken(i, f"{name}: Vacuous.lean does not compile")
        indent_lines(head(base + ".vacuous.log", 6))
        return
    thms = []
    for ln in rdlines(d + "/Vacuous.lean"):
        m = re.match(r"^theorem ([A-Za-z_0-9]*)", ln)
        if m:
            thms.append(m.group(1))
    _, found = axioms(base + ".l", "Vacuous", thms)
    extra = "".join(a + " " for a in found if a not in ("propext", "Classical.choice", "Quot.sound"))
    if extra:
        broken(i, f"{name}: Vacuous.lean depends on {extra}")
        return
    defect(i, f"{name}: extraction exits 0 without a diagnostic for procedures that fault on every input; Lean proves {len(thms)} statements, among them a property and its negation (no sorry, no axiom)")
    indent_text(" ".join(thms) + " ")


G_STATE = ""


def gate_tree(name: str, expr: tuple[str, str] | None = None) -> None:
    """a private copy of the gate controller (EXPR, a pattern and replacement, applied to
    its source), its extraction and the compiled .olean under TMP/proofs/NAME.
    G_STATE: ok | unchanged | gate-fail | rejected | invalid"""
    global G_STATE
    d = f"{TMP}/proofs/{name}"
    src = "examples/gate_controller"
    G_STATE = "ok"
    for sub in ("src/gate_controller", "proofs/extracted", "olean/proofs/extracted"):
        os.makedirs(f"{d}/{sub}", exist_ok=True)
    for f in sorted(Path(src).glob("*.odin")):
        shutil.copy(f, f"{d}/src/gate_controller/")
    if expr:
        orig = rd(f"{src}/gate_controller.odin")
        new = re.sub(*expr, orig, count=1)
        wtext(f"{d}/src/gate_controller/gate_controller.odin", new)
        if new == orig:
            G_STATE = "unchanged"
            return
    if run(["odin", "check", f"{d}/src/gate_controller", "-no-entry-point", *FLAGS], out=f"{d}/gate.log") != 0:
        G_STATE = "gate-fail"
        return
    if run([IR, "extract-lean", "--module", "GateController", f"{d}/src/gate_controller",
            "-o", f"{d}/proofs/extracted/GateController.lean"], out=f"{d}/extract.log") != 0:
        G_STATE = "rejected"
        return
    if run(["lean", "-DwarningAsError=true", f"--root={d}", "-o",
            f"{d}/olean/proofs/extracted/GateController.olean",
            f"{d}/proofs/extracted/GateController.lean"], out=f"{d}/lean.log") != 0:
        G_STATE = "invalid"


def witness(name: str, expr: str, tag: str) -> bool:
    """does the Lean Bool EXPR hold on the extraction of tree NAME?"""
    d = f"{TMP}/proofs/{name}"
    wr(f"{d}/witness.{tag}.lean", [
        "import proofs.extracted.GateController",
        "open GateController",
        "def fresh : State := init default 100",
        "def run (evs : List Event) (s : State) : Option State := evs.foldlM (fun s e => (step s e).map (·.1)) s",
        f"#guard {expr}",
    ])
    return run(["lean", f"{d}/witness.{tag}.lean"], out=f"{d}/witness.{tag}.log", env=lean_env(f"{d}/olean")) == 0


def proof_mutants() -> None:
    """The production proofs (read only) against re-extracted mutants of the gate
    controller."""
    if not selected("proofs"):
        return
    proofs = "proofs/GateControllerProofs.lean"
    if not Path(proofs).is_file():
        skip("PV0", f"{proofs} does not exist")
        return
    snap = f"{TMP}/proofs.snapshot.lean"   # the file may change while the suite runs
    shutil.copy(proofs, snap)
    proofs = snap
    gate_tree("base")
    if G_STATE != "ok":
        broken("PV0", f"the gate controller does not extract and compile: {G_STATE}")
        return
    st = run(["lean", "-DwarningAsError=true", proofs], out=f"{TMP}/proofs/base/proofs.log",
             env=lean_env(f"{TMP}/proofs/base/olean"))
    if st != 0:
        broken("PV0", f"proofs/GateControllerProofs.lean does not compile against a fresh extraction (lean exit {st})")
        indent_lines([cut(ln, 200) for ln in head(f"{TMP}/proofs/base/proofs.log", 5)])
        return
    pass_("PV0", f"proofs/GateControllerProofs.lean ({grep_count(r'^theorem', proofs)} theorems) compiles against a fresh private extraction, warnings as errors")
    for row in rdlines(HERE + "/proof_mutants.tsv"):
        if not row or row.startswith("#"):
            continue
        mid, kind, pattern, replacement, wit, what = row.split("\t", 5)
        if not mid:
            continue
        d = f"{TMP}/proofs/{mid}"
        gate_tree(mid, (pattern, replacement))
        if G_STATE != "ok":
            broken(f"PV.{mid}", f"mutant is not usable: {G_STATE}")
            continue
        if not witness(mid, wit, "mutant"):
            broken(f"PV.{mid}", "the witness does not hold on the mutant")
            indent_lines(head(f"{d}/witness.mutant.log", 3))
            continue
        shutil.copy(f"{d}/witness.mutant.lean", f"{TMP}/proofs/base/witness.{mid}.lean")
        if run(["lean", f"{TMP}/proofs/base/witness.{mid}.lean"], out=f"{TMP}/proofs/base/witness.{mid}.log",
               env=lean_env(f"{TMP}/proofs/base/olean")) == 0:
            broken(f"PV.{mid}", "the witness also holds on the original: the mutant is not a behaviour change")
            continue
        st = run(["lean", "-DwarningAsError=true", proofs], out=f"{d}/proofs.log", env=lean_env(f"{d}/olean"))
        if st != 0:
            first = ""
            for ln in rdlines(f"{d}/proofs.log"):
                m = re.search(r"error[^:]*: .*", ln)
                if m:
                    first = m.group(0)
                    break
            pass_(f"PV.{mid}", f"{kind} mutant is killed ({what}): {cut(first, 90)}")
        elif kind == "control":
            defect(f"PV.{mid}", f"control mutant survives every theorem ({what})")
        else:
            defect(f"PV.{mid}", f"mutant survives every theorem: {what}")
            indent_text(f"witness (true on the mutant, false on the original): {wit}")


def tail_files(paths, n: int) -> list[str]:
    """tail -n N over several files (with headers), missing files are skipped."""
    out: list[str] = []
    present = [p for p in paths if Path(p).exists()]
    for k, p in enumerate(present):
        if len(paths) > 1:
            if k:
                out.append("")
            out.append(f"==> {p} <==")
        out += rdlines(p)[-n:]
    return out


def check_lean(i: str, want: int, pat: str, what: str, *args: str) -> None:
    log = f"{TMP}/tool/{i}.log"
    st = run([IR, "check-lean", *args], out=log)
    if st == want and (not pat or pat in rd(log)):
        pass_(i, f"check-lean {what} (exit {st})")
    else:
        defect(i, f"check-lean {what}: exit {st}, wanted {want}" + (f" and '{pat}'" if pat else ""))
        indent_lines([cut(ln.replace(PWD + "/", ""), 200) for ln in head(log, 3)])


def tooling() -> None:
    """determinism, check-lean on fresh / edited / stale / forged files, and
    whether `raven-lean prove` can check proofs against a stale .olean."""
    if not selected("tooling"):
        return
    d = f"{TMP}/tool"
    src = f"{FXDIR}/c03_state/case.odin"
    os.makedirs(f"{d}/src", exist_ok=True)
    run([IR, "extract-lean", src, "-o", f"{d}/a.lean"], out=f"{d}/a.log")
    run([IR, "extract-lean", src, "-o", f"{d}/b.lean"], out=f"{d}/b.log")
    run([IR, "extract-lean", src], out=f"{d}/c.lean", err=f"{d}/c.log")
    if nonempty(f"{d}/a.lean") and same_file(f"{d}/a.lean", f"{d}/b.lean") and same_file(f"{d}/a.lean", f"{d}/c.lean"):
        pass_("T1", f"three extractions of c03_state are byte-identical ({Path(d, 'a.lean').stat().st_size} bytes; -o and stdout)")
    else:
        defect("T1", "extraction is not deterministic")
    a = rd(f"{d}/a.lean")
    check_lean("T2", 0, "", "accepts the fresh extraction", src, f"{d}/a.lean")
    space = sed_s("s/^def reset (s : Acc)/def  reset (s : Acc)/", a)
    wtext(f"{d}/space.lean", space)
    if space == a:
        broken("T3", "the one-space edit did not apply")
    check_lean("T3", 1, "edited by hand", "reports a one-space edit of the body", src, f"{d}/space.lean")
    wtext(f"{d}/appended.lean", a + "theorem extra : True := trivial\n")
    check_lean("T4", 1, "edited by hand", "reports text appended after the namespace", src, f"{d}/appended.lean")
    wtext(f"{d}/prefixed.lean", "-- a comment before the header\n" + a)
    check_lean("T5", 1, "", "refuses a file with a line before the header", src, f"{d}/prefixed.lean")
    # a forged file: body edited and the recorded hash recomputed
    forged = sed_s("s/b := (3 : Int16)/b := (4 : Int16)/", a)
    wtext(f"{d}/forged.tmp", forged)
    fl = split_lines(forged)
    body_from = next((k for k, ln in enumerate(fl) if ln.startswith("set_option")), len(fl))
    body = "".join(ln + "\n" for ln in fl[body_from:])
    total = hashlib.sha256(body.encode("utf-8", errors="surrogateescape")).hexdigest()
    forged2 = sed_s(f"s/^-- body-sha256: .*/-- body-sha256: {total}/", forged)
    wtext(f"{d}/forged.lean", forged2)
    if forged2 == a:
        broken("T6", "the forgery did not apply")
    check_lean("T6", 1, "stale", "reports an edited body with a recomputed hash as stale", src, f"{d}/forged.lean")
    # a definition smuggled into the header block (comment lines are not hashed)
    al = split_lines(a)
    hl = al[:2] + ["-- note -/ def smuggled : Nat := 1 /-"] + al[2:]
    wr(f"{d}/header.lean", hl)
    check_lean("T7", 1, "stale", "reports an extra header line as stale", src, f"{d}/header.lean")
    check_lean("T8", 1, "stale", "reports an extraction made without --checked as stale under --checked",
               "--checked", src, f"{d}/a.lean")
    check_lean("T9", 1, "stale", "reports another --module as stale", "--module", "Other", src, f"{d}/a.lean")
    shutil.copy(src, f"{d}/src/case.odin")
    run([IR, "extract-lean", f"{d}/src/case.odin", "-o", f"{d}/src.lean"], out=f"{d}/t10a.log")
    with open(f"{d}/src/case.odin", "ab") as f:
        f.write(b"// trailing comment\n")
    check_lean("T10", 1, "stale", "reports a stale extraction after a comment-only source change",
               f"{d}/src/case.odin", f"{d}/src.lean")
    # the same unchanged file under another spelling of its path
    st = run([IR, "check-lean", f"{PWD}/{src}", f"{d}/a.lean"], out=f"{d}/t11.log")
    if st == 0:
        pass_("T11", "check-lean accepts the unchanged source under an absolute path")
    else:
        defect("T11", f"check-lean: unchanged source, other spelling of the same path: exit {st}")
        indent_lines([cut(ln.replace(PWD + "/", "<repo>/"), 200) for ln in head(f"{d}/t11.log", 4)])
    # a two-file package and the examples (read only)
    for p in ("tests/ir_corpus/valid/pkg_two_files", "examples/gate_controller", "examples/lamp_timer"):
        nm = os.path.basename(p)
        os.makedirs(f"{d}/{nm}", exist_ok=True)
        ok = (run([IR, "extract-lean", "--module", "Pkgx", p, "-o", f"{d}/{nm}/Pkgx.lean"], out=f"{d}/{nm}/x.log") == 0
              and run([IR, "extract-lean", "--module", "Pkgx", p, "-o", f"{d}/{nm}/again.lean"]) == 0
              and same_file(f"{d}/{nm}/Pkgx.lean", f"{d}/{nm}/again.lean")
              and leanc(f"{d}/{nm}/Pkgx.olean", f"{d}/{nm}/Pkgx.lean", f"{d}/{nm}/lean.log") == 0)
        if ok:
            pass_(f"T12.{nm}", f"directory package {p}: deterministic extraction, Lean compiles it")
        else:
            defect(f"T12.{nm}", f"directory package {p}: extraction or compilation failed")
            indent_lines(tail_files([f"{d}/{nm}/x.log", f"{d}/{nm}/lean.log"], 4))
    stale_olean()


def stale_olean() -> None:
    """`raven-lean prove FILE` builds the local modules FILE imports before it checks
    FILE. The imports are found with a line regex. An import the regex does not
    see is not rebuilt, and Lean then loads whatever .olean an earlier build left."""
    d = f"{TMP}/tool/stale"
    os.makedirs(f"{d}/proofs/extracted", exist_ok=True)
    os.makedirs(f"{d}/mut", exist_ok=True)
    for f in sorted(Path("examples/gate_controller").glob("*.odin")):
        shutil.copy(f, f"{d}/mut/")
    orig_src = rd("examples/gate_controller/gate_controller.odin")
    wtext(f"{d}/mut/gate_controller.odin",
          orig_src.replace("SENSOR_FAULT :: u16(65000)", "SENSOR_FAULT :: u16(64000)", 1))
    run([IR, "extract-lean", "--module", "GateController", "examples/gate_controller", "-o", f"{d}/original.lean"],
        out=f"{d}/x1.log")
    run([IR, "extract-lean", "--module", "GateController", f"{d}/mut", "-o", f"{d}/mutant.lean"], out=f"{d}/x2.log")
    if not (nonempty(f"{d}/original.lean") and nonempty(f"{d}/mutant.lean")) or same_file(f"{d}/original.lean", f"{d}/mutant.lean"):
        broken("T13", "could not prepare the two extractions")
        return
    wtext(f"{d}/Limit.lean", "import proofs.extracted.GateController\ntheorem sensor_limit : GateController.SENSOR_FAULT = 65000 := rfl\n")
    wtext(f"{d}/LimitIndented.lean", " import proofs.extracted.GateController\ntheorem sensor_limit : GateController.SENSOR_FAULT = 65000 := rfl\n")

    def prove(f: str, log: str) -> int:
        # the production tool, read only: the compiled bin/raven-lean
        e = dict(ENV)
        e["RAVEN_LEAN_SRC"] = d
        e["RAVEN_LEAN_OLEAN"] = f"{d}/olean"
        return run(["bin/raven-lean", "prove", f], out=log, env=e)

    shutil.copy(f"{d}/original.lean", f"{d}/proofs/extracted/GateController.lean")
    st = prove(f"{d}/Limit.lean", f"{d}/p1.log")
    if st != 0:
        broken("T13", f"raven-lean prove rejects the true theorem (exit {st})")
        indent_lines(rdlines(f"{d}/p1.log")[-3:])
        return
    shutil.copy(f"{d}/mutant.lean", f"{d}/proofs/extracted/GateController.lean")
    st = prove(f"{d}/Limit.lean", f"{d}/p2.log")
    if st == 0:
        defect("T13", "raven-lean prove accepts 'SENSOR_FAULT = 65000' although the extraction on disk says 64000")
        return
    pass_("T13", f"raven-lean prove rebuilds a changed extraction: 'SENSOR_FAULT = 65000' passes on the original (exit 0) and fails on the 64000 mutant (exit {st})")
    # rebuild the original .olean, then swap the mutant extraction in again
    shutil.copy(f"{d}/original.lean", f"{d}/proofs/extracted/GateController.lean")
    if prove(f"{d}/Limit.lean", f"{d}/p3.log") != 0:
        broken("T14", "could not rebuild the original")
        return
    shutil.copy(f"{d}/mutant.lean", f"{d}/proofs/extracted/GateController.lean")
    st = prove(f"{d}/LimitIndented.lean", f"{d}/p4.log")
    if st == 0:
        defect("T14", "raven-lean prove: with ' import ...' (one leading space) the theorem 'SENSOR_FAULT = 65000' is accepted (exit 0, axiom audit ok) although proofs/extracted/GateController.lean says 64000; the stale .olean was used")
        indent_lines([cut(ln.replace(PWD + "/", ""), 200) for ln in rdlines(f"{d}/p4.log")[-1:]])
    else:
        pass_("T14", f"raven-lean prove does not use a stale .olean for an indented import (exit {st})")


def need(name: str) -> None:
    """measure a control fixture that an earlier group of this run did not."""
    if not selected(name):
        return
    if Path(f"{TMP}/out/{name}.got").is_file():
        return
    os.makedirs(f"{TMP}/out", exist_ok=True)
    prepare(name, f"{FXDIR}/{name}", f"{TMP}/out/{name}")
    if P_STATE != "measured":
        broken(f"N.{name}", f"control {name} could not be measured: {P_STATE}")


def all_sections() -> None:
    global GROUP
    GROUP = "controls"
    section("positive controls: native Odin vs extracted Lean")
    for k, nm in enumerate(["c01_arith", "c02_control", "c03_state", "c04_faults", "c05_checked_default",
                            "c06_update_results", "c07_proc_order", "c08_minmax", "c09_struct_lit",
                            "c10_hygiene", "c11_unicode", "c12_constants"], 1):
        fixture(f"C{k}", nm)

    GROUP = "sens"
    section("the detector sees semantic edits of the generated Lean")
    for nm in ("c01_arith", "c02_control", "c03_state", "c04_faults"):
        need(nm)
    sensitivity("S1", "c01_arith", "s|(a.toInt / 2 ^ n.toNat)|(a.toInt / 2 ^ n.toNat + 1)|")
    sensitivity("S2", "c01_arith", "s/Int.tdiv/Int.fdiv/g")
    sensitivity("S3", "c04_faults", "s/∧ b.toInt = -1 then none/∧ b.toInt = -2 then none/")
    sensitivity("S4", "c04_faults", "s/a.toInt + b.toInt ≤ 127 then/a.toInt + b.toInt ≤ 128 then/")
    sensitivity("S5", "c03_state", "s/s := { s with v := (snap.v + second) }/s := { s with v := (snap.v - second) }/")
    sensitivity("S6", "c02_control", "s/return (30 : Int32)/return (31 : Int32)/")

    GROUP = "mutants"
    section("Odin mutants of the controls: the re-extracted Lean follows native Odin")
    need("c02_control")
    need("c03_state")
    mutants("M2", "c02_control")
    mutants("M3", "c03_state")

    GROUP = "findings"
    section("findings")
    for k, nm in ((2, "l02_namespace_type"), (3, "l03_namespace_local"), (4, "l04_local_rename"),
                  (5, "l05_mut_shadow"), (8, "l08_keywords"), (10, "l10_generated_names"),
                  (11, "l11_unicode"), (13, "l13_core_namespace"), (15, "l15_temp_capture"),
                  (16, "l16_static_local")):
        fixture(f"L{k}", nm)
    vacuous("L18", "l18_always_fault")

    GROUP = "rejected"
    section("valid Odin outside the fragment is refused")
    rejected("R1", "r01_partial_switch", 5, "E_SWITCH_NON_EXHAUSTIVE")
    rejected("R2", "r02_casts", 8, "E_UNKNOWN_CALL", "E_TYPE_MISMATCH", "E_UNSUPPORTED_TYPE")
    rejected("R3", "r03_outside_fragment", 26, "E_GLOBAL_VAR", "E_PLATFORM_INT", "E_FLOAT", "E_LOOP",
             "E_DEFER", "E_MULTI_POINTER", "E_STATE_ESCAPE", "E_ARRAY", "E_SLICE", "E_ADDRESS_OF",
             "E_RAW_POINTER", "E_BRANCH", "E_POLYMORPHIC")
    rejected("R4", "r04_recursion", 2, "E_RECURSION")

    GROUP = "tooling"
    section("tooling: determinism, check-lean, stale .olean")
    tooling()

    GROUP = "proofs"
    section("production proofs against re-extracted mutants")
    proof_mutants()


def main() -> None:
    section("private raven-ir")
    if run(["odin", "build", "ir/cmd", f"-out:{IR}", "-o:minimal", *FLAGS], out=f"{TMP}/build.log") == 0:
        pass_("P0", f"ir/cmd builds into {IR}")
    else:
        broken("P0", "ir/cmd does not build")
        indent_lines(head(f"{TMP}/build.log", 10))
        return
    emit(f"lean: {(split_lines(capture(['lean', '--version'])) or [''])[0]}")
    emit(f"odin: {(split_lines(capture(['odin', 'version'])) or [''])[0]}")
    all_sections()


def finish() -> int:
    np_, nd, nb, ns = len(PASS_IDS), len(DEFECT_IDS), len(BROKEN_IDS), len(SKIP_IDS)
    status = 0
    if nd > 0:
        status = 1
    if nb > 0:
        status = 2
    emit()
    emit(f"summary: {np_} pass, {nd} defect, {nb} broken, {ns} skip, {secs()}s")
    if nd > 0:
        emit("defects: " + " ".join(DEFECT_IDS) + " ")
    if nb > 0:
        emit("broken: " + " ".join(BROKEN_IDS) + " ")
    return status


if __name__ == "__main__":
    main()
    code = finish()
    _logf.close()
    code = _scratch.finish(code)
    print(f"exit status: {code}")
    sys.exit(code)
