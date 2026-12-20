#!/usr/bin/env python3
"""Adversarial regression suite for the ITF parser, typed decoders, drivers,
schema codegen and shrinker. Python 3.13 implementation (same checks, ids,
result lines and exit codes). See impl-plans/fable-itf.md for the findings.

    mise exec -- python tests/adversarial/itf/run.py

Deterministic, runs from any directory, writes only under a fresh
.raven/fable-itf.XXXXXX directory (retained on failure or opt-in).
Production sources are never modified; codegen runs in a sandbox copy.

Result lines:
  PASS    <id>  a control or a property that holds
  DEFECT  <id>  a real defect is still present (the suite then exits 1)
  BROKEN  <id>  the harness could not make its measurement: a positive
                control failed or a rejection had an unexpected cause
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
os.chdir(ROOT)
HERE = Path("tests/adversarial/itf")
(ROOT / ".raven").mkdir(exist_ok=True)
TMP = Path((_scratch := Scratch(ROOT / ".raven", "fable-itf.trace cases.")).path)
LOG = TMP / "run.log"
(TMP / "fx").mkdir()
(TMP / "out").mkdir()
PASS_IDS: list[str] = []
DEFECT_IDS: list[str] = []
BROKEN_IDS: list[str] = []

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


def fx(name: str, doc: str) -> Path:
    p = TMP / "fx" / f"{name}.json"
    p.write_text(doc + "\n", encoding="utf-8")
    return p


def hexof(s: str) -> str:
    return s.encode("utf-8").hex()


def grep(pattern: str, text: str, flags: int = 0) -> bool:
    return re.search(pattern, text, re.MULTILINE | flags) is not None


def run_bin(argv: list[str], cwd: Path | None = None) -> tuple[int, str]:
    """Return (status, stdout+stderr with trailing newlines stripped)."""
    try:
        cp = subprocess.run(
            [str(a) for a in argv],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            cwd=cwd,
            check=False,
        )
    except OSError as e:
        return 127, f"cannot execute {argv[0]}: {e}"
    st = cp.returncode
    if st < 0:  # killed by a signal: shell convention
        st = 128 - st
    return st, cp.stdout.decode("utf-8", "replace").rstrip("\n")


class R:
    status = 0
    out = ""


def run_r(argv: list[str], cwd: Path | None = None) -> None:
    R.status, R.out = run_bin(argv, cwd)


# --- strict trace parser ------------------------------------------------------
def probe_trace(path: Path) -> tuple[int, str]:
    return run_bin([TMP / "probe", "trace", path])


def want_reject(i: str, name: str, doc: str, kinds: str, why: str) -> None:
    p = fx(name, doc)
    st, out = probe_trace(p)
    m = re.match(rf"REJECT kind=({kinds}) detail=", out)
    if st != 0:
        broken(i, f"probe exited {st} on {name}: {out}")
    elif m:
        pass_(i, f"{name} rejected ({m.group(1)})")
    elif out.startswith("ACCEPT"):
        defect(i, why)
        emit(f"        input:    {doc}")
        emit(f"        expected: REJECT kind={kinds}")
        emit(f"        observed: {out}")
    else:
        broken(i, f"{name} rejected for an unexpected cause: {out}")


def want_accept(i: str, name: str, doc: str, pattern: str) -> None:
    p = fx(name, doc)
    st, out = probe_trace(p)
    if st == 0 and re.search(pattern, out):
        pass_(i, f"control {name}: {out}")
    else:
        broken(i, f"control {name} expected /{pattern}/, got (status {st}): {out}")


def want_detail(i: str, name: str, doc: str, kind: str, text: str) -> None:
    p = fx(name, doc)
    st, out = probe_trace(p)
    want = f"REJECT kind={kind} detail={hexof(text)}"
    if st != 0:
        broken(i, f"probe exited {st} on {name}: {out}")
    elif out == want:
        pass_(i, f'{name}: {kind} detail "{text}" intact after the trace arena was released')
    elif out.startswith(f"REJECT kind={kind} detail="):
        defect(
            i,
            f"Decode_Fault.detail for {kind} points into the trace arena that parse_trace "
            "already destroyed (use after free in every caller that prints the error)",
        )
        emit(f"        input:    {doc}")
        emit(f'        expected: {want}   ("{text}")')
        emit(f"        observed: {out}   (0xdd = freed memory)")
    else:
        broken(i, f"{name}: expected kind {kind}, got: {out}")


# First diagnostic line of the adversarial runner without the path, or PASS.
def sig(path: Path) -> str:
    try:
        cp = subprocess.run(
            [str(TMP / "adv_runner"), str(path)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            check=False,
        )
    except OSError:
        return "CRASH status=127"
    st = cp.returncode
    if st < 0:
        st = 128 - st
    if st == 0:
        return "PASS"
    if st != 1:
        return f"CRASH status={st}"
    lines = cp.stderr.decode("utf-8", "replace").splitlines()
    if not lines:
        return ""
    prefix = f"{path} "
    return lines[0].removeprefix(prefix) if lines[0].startswith(prefix) else ""


SHRUNK: Path | None = None


def shrink_case(i: str, name: str, doc: str, mode: str, why: str) -> None:
    global SHRUNK
    p_in = fx(name, doc)
    p_out = TMP / "out" / f"{name}.short.json"
    s_in = sig(p_in)
    if s_in == "PASS" or s_in.startswith("CRASH") or not s_in:
        broken(i, f"fixture {name} does not fail cleanly on the runner: '{s_in}'")
        return
    shrink_log = TMP / "out" / f"{name}.shrink.log"
    st, out = run_bin(["python", "quint-odin/shrink.py", p_in, p_out, "--runner", TMP / "adv_runner"])
    shrink_log.write_text(out + ("\n" if out else ""), encoding="utf-8")
    if st != 0:
        if mode == "faithful" and not p_out.exists():
            pass_(i, f"{name}: shrinker refused (status {st}) instead of rewriting the trace")
        else:
            defect(i, f"{why} (shrinker exited {st})")
            indent(out)
        return
    if not p_out.exists() or p_out.stat().st_size == 0:
        broken(i, f"{name}: shrinker exited 0 without an output file")
        return
    s_out = sig(p_out)
    SHRUNK = p_out
    if s_out == s_in:
        pass_(i, f"{name}: shrunk trace reproduces '{s_in}'")
    else:
        defect(i, why)
        emit(f"        input fails with:   {s_in}")
        emit(f"        shrunk fails with:  {s_out}")
        emit(f"        shrinker said:      {out.replace(chr(10), ';')}")
        emit(f"        shrunk trace:       {p_out.read_bytes()[:400].decode('utf-8', 'replace').splitlines()[0] if p_out.stat().st_size else ''}")


def legacy_case(i: str, name: str, doc: str, why: str) -> None:
    p = fx(name, doc)
    _, p_out = probe_trace(p)
    if not p_out.startswith("REJECT"):
        broken(i, f"fixture {name} is not rejected by the strict parser: {p_out}")
        return
    run_r([TMP / "legacy_replay", p])
    if R.status == 0:
        defect(i, why)
        emit(f"        input:    {doc}")
        emit(f"        strict:   {p_out}")
        emit("        expected: default runner (replay/, bin/raven-quint replay|test) exits non-zero")
        emit(f"        observed: exit 0, {R.out}")
    else:
        pass_(i, f"{name} rejected by the default runner too (exit {R.status})")


def tamper(src: Path, dst: Path, a: str, b: str) -> bool:
    """Exact, checked text substitution (exactly one occurrence)."""
    s = src.read_text(encoding="utf-8")
    if len(s.split(a)) != 2:
        return False
    dst.write_text(s.replace(a, b, 1), encoding="utf-8")
    return True


def decode_case(i: str, name: str, frm: str, to: str, cause: str) -> None:
    dst = TMP / "fx" / f"{name}.json"
    if not tamper(TMP / "fx" / "rich_ok.json", dst, frm, to):
        broken(i, f"{name}: substitution did not apply exactly once")
        return
    run_r([TMP / "rich_runner", dst])
    if R.status == 0:
        defect(i, f"generated decoder accepted ill-typed data ({name}: {frm} -> {to})")
        indent(head(R.out, 5))
    elif R.status == 1 and "kind DECODE" in R.out and grep(cause, R.out):
        detail = ""
        for line in R.out.splitlines():
            if re.search("detail:", line):
                detail = line.lstrip(" ")
                break
        pass_(i, f"{name}: {detail}")
    else:
        broken(i, f"{name} failed for an unexpected cause (status {R.status}), wanted /{cause}/")
        indent(head(R.out, 8))


class G:
    status = 0
    out = ""


def codegen_sandbox(d: str, spec: str, manifest: str) -> None:
    cg = TMP / "cg"
    (cg / d).mkdir(parents=True, exist_ok=True)
    shutil.copy(HERE / "fixtures" / spec, cg / spec)
    shutil.copy(HERE / "fixtures" / "gen_main.odin", cg / d / "main.odin")
    (cg / d / "raven.model.json").write_text(manifest + "\n", encoding="utf-8")
    G.status, G.out = run_bin(
        ["python", ROOT / "quint-odin" / "codegen.py", "generate", f"{d}/raven.model.json"], cwd=cg
    )


def grep_n(pattern: str, path: Path, after: int = 0) -> str:
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    out: list[str] = []
    last = -1
    for idx, line in enumerate(lines):
        if pattern in line:
            for j in range(max(idx, last + 1), min(idx + after, len(lines) - 1) + 1):
                out.append(f"{j + 1}{':' if j == idx else '-'}{lines[j]}")
            last = max(last, idx + after)
    return "\n".join(out)


def odin_build(src: str | Path, out: Path, logfile: Path) -> bool:
    st, o = run_bin(["odin", "build", src, f"-out:{out}"])
    logfile.write_text(o + "\n", encoding="utf-8")
    return st == 0


def main() -> None:
    global SHRUNK
    emit(f"adversarial ITF suite; root {ROOT}")

    section("build")
    for src, name in ((HERE / "probe", "probe"), ((HERE / "runner"), "adv_runner"), (Path("replay"), "legacy_replay")):
        logf = TMP / f"build.{name}.log"
        if not odin_build(src, TMP / name, logf):
            broken("BUILD", f"odin build {src} failed")
            indent(logf.read_text(encoding="utf-8"))
            return
        emit(f"built {src} -> {TMP / name}")

    section("A. differential: strict JSON parser and Big_Int conversions vs independent oracles")
    diffdir = TMP / "diff"
    st, o = run_bin(["python", HERE / "diff.py", "gen", diffdir])
    if o:
        emit(o)
    if st != 0:
        broken("A0", "case generation failed")
    else:
        pst = []
        for kind in ("json", "int"):
            with open(diffdir / f"{kind}.out", "wb") as so, open(diffdir / f"{kind}.err", "wb") as se:
                cp = subprocess.run([str(TMP / "probe"), kind, str(diffdir / f"{kind}.cases")], stdout=so, stderr=se, check=False)
            pst.append(cp.returncode)
        if pst[0] != 0 or pst[1] != 0:
            defect("A1", f"probe crashed on the differential corpus (see {diffdir}/*.err)")
        else:
            st, o = run_bin(["python", HERE / "diff.py", "check", diffdir])
            if o:
                emit(o)
            if st == 0:
                pass_("A1", "json_parse and big_to_int agree with the oracles on every case")
            elif st == 1:
                defect("A1", "json_parse / big_to_int disagree with the oracle (mismatches listed above)")
            else:
                broken("A1", f"oracle inconsistency (status {st})")

    section("B. parse_trace: structural fail-closed checks")
    want_accept("B0a", "ok_meta", '{"#meta":{"source":"x.qnt"},"vars":["x"],"states":[{"#meta":{"index":0},"x":1}],"loop":0}', r"^ACCEPT states=1 records=1 vars=1 loop=0$")
    want_accept("B0b", "ok_two", '{"vars":["x","y"],"states":[{"x":1,"y":{"#set":[]}},{"y":{"#set":[1]},"x":2}]}', r"^ACCEPT states=2 records=2 vars=2 loop=none$")
    want_reject("B0c", "ctl_array_state", '{"vars":[],"states":[[]]}', "Type_Mismatch", "control")
    why1 = 'parse_trace accepts a state that is not a record (Trace.states is documented "each a Record"; run_step asserts it)'
    want_reject("B1a", "state_is_set", '{"vars":[],"states":[{"#set":[]}]}', "Type_Mismatch|Bad_Sentinel|Bad_Trace", why1)
    want_reject("B1b", "state_is_bigint", '{"vars":[],"states":[{"#bigint":"1"}]}', "Type_Mismatch|Bad_Sentinel|Bad_Trace|Bad_Big_Int", why1)
    want_reject("B1c", "state_is_tuple_with_meta", '{"vars":[],"states":[{"#meta":{"index":0},"#tup":[]}]}', "Type_Mismatch|Bad_Sentinel|Bad_Trace", why1)
    want_reject("B1d", "state_is_map", '{"vars":["x"],"states":[{"x":1},{"#map":[]}]}', "Type_Mismatch|Bad_Sentinel|Bad_Trace", why1)
    want_accept("B2a", "loop_last", '{"vars":["x"],"states":[{"x":1},{"x":2}],"loop":1}', r"^ACCEPT states=2 records=2 vars=1 loop=1$")
    want_reject("B2b", "loop_eq_len", '{"vars":["x"],"states":[{"x":1},{"x":2}],"loop":2}', "Overflow|Bad_Trace", "parse_trace accepts loop == len(states), an index past the last state (off by one: n > len instead of n >= len)")
    want_reject("B2c", "loop_empty", '{"vars":[],"states":[],"loop":0}', "Overflow|Bad_Trace", "parse_trace accepts loop 0 on a trace with no states")
    want_reject("B2d", "ctl_loop_far", '{"vars":["x"],"states":[{"x":1}],"loop":7}', "Overflow|Bad_Trace", "control")
    why3 = 'parse_trace ignores "vars": states that omit a declared variable, carry an undeclared one, or a vars list with duplicates are accepted'
    want_reject("B3a", "vars_missing_in_state", '{"vars":["x","y"],"states":[{"x":1,"y":2},{"x":1}]}', "Missing_Field|Bad_Trace|Unexpected_Field", why3)
    want_reject("B3b", "vars_extra_in_state", '{"vars":["x"],"states":[{"x":1,"ghost":2}]}', "Unexpected_Field|Bad_Trace|Missing_Field", why3)
    want_reject("B3c", "vars_duplicate", '{"vars":["x","x"],"states":[{"x":1}]}', "Bad_Trace|Duplicate_Key|Duplicate_Element|Unexpected_Field", why3)

    section("C. error details after parse_trace released its arena")
    want_detail("C0a", "ctl_static_detail", '{"vars":[],"states":[]} x', "Trailing_Data", "data after top-level value")
    want_detail("C0b", "ctl_static_missing", '{"vars":[]}', "Missing_Field", "states")
    want_detail("C1a", "uaf_dup_key", '{"vars":[],"states":[{"dupkey_abcdefgh":1,"dupkey_abcdefgh":2}]}', "Duplicate_Key", "dupkey_abcdefgh")
    want_detail("C1b", "uaf_sentinel", '{"vars":[],"states":[{"x":{"#weird_sentinel":1}}]}', "Bad_Sentinel", "#weird_sentinel")
    want_detail("C1c", "uaf_bigint", '{"vars":[],"states":[{"x":{"#bigint":"000123456789"}}]}', "Bad_Big_Int", "000123456789")
    want_detail("C1d", "uaf_top_key", '{"vars":[],"states":[],"surprise_key_xyz":1}', "Bad_Trace", "surprise_key_xyz")

    section("D. Driver: failure reporting on hostile traces")
    ok4 = '{"vars":["n","op","v"],"states":[{"op":"init","n":0,"v":0},{"op":"set","n":5,"v":5},{"op":"add","n":2,"v":7},{"op":"bad","n":1,"v":8},{"op":"add","n":1,"v":10},{"op":"add","n":1,"v":11}]}'
    p = fx("drv_clean", '{"vars":["n","op","v"],"states":[{"op":"init","n":0,"v":0},{"op":"set","n":5,"v":5},{"op":"add","n":2,"v":7}]}')
    run_r([TMP / "adv_runner", p])
    if R.status == 0 and "Replayed 1 traces (adversarial) leaks=0 bad_frees=0" in R.out:
        pass_("D0a", "control: clean trace replays")
    else:
        broken("D0a", f"clean trace did not replay (status {R.status}): {R.out}")
    p = fx("drv_bad", ok4)
    if sig(p) == "step 3 action bad kind STATE_MISMATCH":
        pass_("D0b", "control: seeded implementation bug is caught at step 3")
    else:
        broken("D0b", f"seeded bug not reported as expected: {sig(p)}")
    n = 0
    for d in ('{"vars":[],"states":[{"#set":[]}]}', '{"vars":["n","op","v"],"states":[{"op":"init","n":0,"v":0},{"#bigint":"1"}]}'):
        n += 1
        p = fx(f"drv_nonrecord_{n}", d)
        run_r([TMP / "adv_runner", p])
        if R.status == 1 and grep(r" step [0-9]+ action [^ ]+ kind (PARSE|BAD_TRACE|DECODE)", R.out):
            pass_(f"D1.{n}", "non-record state reported as a typed failure")
        elif R.status == 0:
            defect(f"D1.{n}", "driver replayed a trace whose state is not a record")
        else:
            defect(
                f"D1.{n}",
                f"Driver runner crashes (no step diagnostic, exit status {R.status}) on a parsed trace "
                "whose state is not a record: run_step does tr.states[i].(Record) unchecked",
            )
            emit(f"        input:    {d}")
            emit("        expected: exit 1 with '<path> step N action - kind PARSE|BAD_TRACE|DECODE'")
            emit(f"        observed: exit {R.status}; {' '.join(R.out.splitlines()[:2])} ")

    section("E. shrink.py: the shrunk trace must be a faithful prefix")
    SHRUNK = None
    shrink_case("E0", "shrink_control", ok4, "must_shrink", "control: plain trace with a seeded failure at step 3")
    shrunk_ok = False
    if SHRUNK is not None:
        try:
            shrunk_ok = len(json.loads(SHRUNK.read_text(encoding="utf-8"))["states"]) == 4
        except (ValueError, KeyError, TypeError):
            shrunk_ok = False
    if shrunk_ok:
        pass_("E0b", "control: minimal prefix has 4 states")
    else:
        broken("E0b", "control prefix is not 4 states")
    shrink_case(
        "E1", "shrink_precision",
        '{"vars":["n","op","v"],"states":[{"op":"init","n":0,"v":0},{"op":"set","n":9007199254740993,"v":9007199254740993},{"op":"add","n":1,"v":9007199254740994},{"op":"bad","n":1,"v":9007199254740995},{"op":"add","n":1,"v":9007199254740997}]}',
        "faithful",
        'shrinker silently changes integer values above 2^53 (JSON.parse round trip) and reports a failure the input trace does not have; the "minimal" trace it writes also fails on a correct implementation',
    )
    SHRUNK = None
    shrink_case(
        "E2", "shrink_loop",
        '{"vars":["n","op","v"],"loop":4,"states":[{"op":"init","n":0,"v":0},{"op":"set","n":5,"v":5},{"op":"add","n":2,"v":7},{"op":"bad","n":1,"v":8},{"op":"add","n":1,"v":10},{"op":"add","n":1,"v":11}]}',
        "must_shrink",
        "shrinker cannot shrink a valid lasso trace",
    )
    if SHRUNK is not None:
        t = json.loads(SHRUNK.read_text(encoding="utf-8"))
        loop = t.get("loop", None) if "loop" in t else "undefined"
        nstates = len(t["states"])
        valid_loop = loop == "undefined" or (
            (isinstance(loop, int) and not isinstance(loop, bool)
             or isinstance(loop, float) and loop.is_integer())
            and 0 <= loop < nstates
        )
        if valid_loop:
            pass_("E2b", "shrunk lasso trace has a valid loop index (or none)")
        else:
            defect("E2b", "shrinker writes a prefix whose loop index points past its last state (prefix() drops loop only when loop > n, not loop >= n)")
            emit(f"        observed: loop={loop} states={nstates}")
    shrink_case(
        "E3", "shrink_dup_key",
        '{"vars":["n","op","v"],"states":[{"op":"init","n":0,"v":0},{"op":"set","n":5,"v":5,"v":6},{"op":"add","n":1,"v":6}]}',
        "faithful",
        "shrinker silently repairs a duplicate-key trace (JSON.parse keeps the last duplicate) and reports a STATE_MISMATCH the input does not have (the input fails with PARSE)",
    )
    shrink_case(
        "E4", "shrink_float",
        '{"vars":["n","op","v"],"states":[{"op":"init","n":0,"v":0},{"op":"set","n":5.0,"v":5},{"op":"bad","n":1,"v":6}]}',
        "faithful",
        "shrinker silently rewrites 5.0 to 5, turning a PARSE failure into a different step failure",
    )

    section("F. default (Stage 1) runner vs strict parser on malformed traces")
    p = fx("legacy_ok", '{"states":[{"op":"init","value":0,"amount":0},{"op":"add","amount":{"#bigint":"5"},"value":5}]}')
    _, p_out = probe_trace(p)
    run_r([TMP / "legacy_replay", p])
    if R.status == 0 and p_out.startswith("ACCEPT"):
        pass_("F0a", "control: valid trace accepted by both")
    else:
        broken("F0a", f"valid legacy trace: strict '{p_out}', legacy status {R.status} {R.out}")
    p = fx("legacy_wrong", '{"states":[{"op":"init","value":0,"amount":0},{"op":"add","amount":5,"value":6}]}')
    run_r([TMP / "legacy_replay", p])
    if R.status != 0 and "step 1 action add" in R.out:
        pass_("F0b", "control: wrong value fails the default runner")
    else:
        broken("F0b", f"legacy runner did not flag a wrong value (status {R.status})")
    whyf = "the default runner (core:encoding/json) replays a malformed trace successfully"
    legacy_case("F1a", "legacy_dup_value_first", '{"states":[{"op":"init","amount":0,"value":0,"value":9}]}', f"{whyf} (duplicate key, contradictory values)")
    legacy_case("F1b", "legacy_dup_value_last", '{"states":[{"op":"init","amount":0,"value":9,"value":0}]}', f"{whyf} (duplicate key, contradictory values)")
    legacy_case("F1c", "legacy_dup_states_first", '{"states":[{"op":"init","amount":0,"value":0}],"states":[{"op":"init","amount":0,"value":9}]}', f'{whyf} (duplicate "states")')
    legacy_case("F1d", "legacy_dup_states_last", '{"states":[{"op":"init","amount":0,"value":9}],"states":[{"op":"init","amount":0,"value":0}]}', f'{whyf} (duplicate "states")')
    legacy_case("F1e", "legacy_dup_bigint", '{"states":[{"op":"init","amount":0,"value":{"#bigint":"9","#bigint":"0"}}]}', f"{whyf} (duplicate #bigint)")
    legacy_case("F2a", "legacy_trailing_text", '{"states":[{"op":"init","amount":0,"value":0}]} trailing garbage', f"{whyf} (data after the top-level value)")
    legacy_case("F2b", "legacy_trailing_doc", '{"states":[{"op":"init","amount":0,"value":0}]}{"states":[{"op":"init","amount":0,"value":9}]}', f"{whyf} (second document after the first)")
    legacy_case("F3a", "legacy_float", '{"states":[{"op":"init","amount":0,"value":0.0}]}', f"{whyf} (non-integer number)")
    legacy_case("F3b", "legacy_exponent", '{"states":[{"op":"init","amount":0,"value":0e0}]}', f"{whyf} (exponent number)")
    legacy_case("F3c", "legacy_leading_zero", '{"states":[{"op":"init","amount":00,"value":0}]}', f"{whyf} (leading zero)")
    legacy_case("F3e", "legacy_trailing_comma", '{"states":[{"op":"init","amount":0,"value":0},]}', f"{whyf} (trailing comma)")
    legacy_case("F3f", "legacy_comment", '{"states":[{"op":"init","amount":0,"value":0}]/* c */}', f"{whyf} (comment)")
    legacy_case("F3g", "legacy_sentinel_sibling", '{"states":[{"op":"init","amount":0,"value":{"#bigint":"0","x":1}}]}', f"{whyf} (sibling key next to #bigint)")

    section("G. codegen: generated decoders on a schema the examples do not cover")
    (TMP / "cg").mkdir(exist_ok=True)
    shutil.copytree("quint-odin", TMP / "cg" / "quint-odin")
    codegen_sandbox("rich", "rich.qnt", '{"spec":"rich.qnt","module":"rich","package":"main","prefix":"rich","action":{"var":"last"},"int_types":{"Expected.small":"u8","Point.x":"i8"}}')
    rich_ready = False
    if G.status != 0:
        defect("G0", "codegen fails on documented-supported constructs (tuples, lists, nested maps, nested sums)")
        indent(G.out)
    elif not odin_build(TMP / "cg" / "rich", TMP / "rich_runner", TMP / "build.rich.log"):
        defect("G0", "codegen exits 0 but the generated Odin does not compile")
        indent(head((TMP / "build.rich.log").read_text(encoding="utf-8"), 20))
    else:
        rich_ready = True
    if rich_ready:
        fx("rich_ok", '{"vars":["grid","id","last","nested","pair","pts","shapes","small"],"states":[{"small":255,"id":7,"pts":{"#set":[{"x":-128,"y":1},{"x":127,"y":{"#bigint":"9223372036854775807"}}]},"grid":{"#map":[[1,{"#set":[{"#tup":[1,"a"]},{"#tup":[2,"a"]}]}],[2,{"#set":[]}]]},"nested":{"#map":[["k",{"#map":[["j",[1,2,3]]]}]]},"pair":{"#tup":[true,{"a":1,"b":"z"}]},"shapes":[{"tag":"Dot","value":{"#tup":[]}},{"tag":"Circle","value":{"center":{"x":0,"y":0},"radius":3}},{"tag":"Poly","value":[{"x":1,"y":2}]},{"tag":"Tagged","value":{"#tup":["t",5]}},{"tag":"Wrapped","value":{"x":3,"y":4}}],"last":{"tag":"Move","value":{"#tup":[11,22]}}}]}')
        run_r([TMP / "rich_runner", TMP / "fx" / "rich_ok.json"])
        o = R.out
        if (
            R.status == 0
            and "leaks=0 bad_frees=0" in o
            and grep(r"^ACTION Cmd_Move\{value = Tuple_[0-9]+\{f0 = 11, f1 = 22\}\}$", o)
            and "small = 255" in o
            and "x = -128" in o
            and "y = 9223372036854775807" in o
            and "radius = 3" in o
            and "Shape_Dot{}" in o
            and "[1, 2, 3]" in o
        ):
            pass_("G0", "rich schema: codegen, compile, exact decode of a valid trace")
        else:
            defect("G0", f"generated decoders reject or mis-decode a valid trace for a supported schema (status {R.status})")
            indent(head(o, 12))
        decode_case("G1a", "rich_u8_overflow", '"small":255', '"small":256', "Overflow: small/256")
        decode_case("G1b", "rich_u8_negative", '"small":255', '"small":-1', "Overflow: small/-1")
        decode_case("G1c", "rich_i8_underflow", '"x":-128', '"x":-129', "Overflow")
        decode_case("G1d", "rich_i64_overflow", "9223372036854775807", "9223372036854775808", "Overflow")
        decode_case("G1e", "rich_unit_payload", '"tag":"Dot","value":{"#tup":[]}', '"tag":"Dot","value":{"#tup":[1]}', "tuple arity mismatch")
        decode_case("G1f", "rich_unknown_tag", '"tag":"Dot"', '"tag":"Dott"', "Type_Mismatch")
        decode_case("G1g", "rich_tuple_arity", '{"#tup":[true,{"a":1,"b":"z"}]}', '{"#tup":[true,{"a":1,"b":"z"},0]}', "tuple arity mismatch")
        decode_case("G1h", "rich_missing_field", '{"center":{"x":0,"y":0},"radius":3}', '{"center":{"x":0,"y":0}}', "Missing_Field")
        decode_case("G1i", "rich_extra_field", '{"center":{"x":0,"y":0},"radius":3}', '{"center":{"x":0,"y":0},"radius":3,"extra":1}', "Unexpected_Field")
        decode_case("G1j", "rich_set_for_map", '"grid":{"#map":[[1,{"#set":[{"#tup":[1,"a"]},{"#tup":[2,"a"]}]}],[2,{"#set":[]}]]}', '"grid":{"#set":[]}', "expected map")
        decode_case("G1k", "rich_set_for_list", '"shapes":[{"tag":"Dot","value":{"#tup":[]}},{"tag":"Circle","value":{"center":{"x":0,"y":0},"radius":3}},{"tag":"Poly","value":[{"x":1,"y":2}]},{"tag":"Tagged","value":{"#tup":["t",5]}},{"tag":"Wrapped","value":{"x":3,"y":4}}]', '"shapes":{"#set":[]}', "expected list")
        decode_case("G1l", "rich_list_for_set", '"pts":{"#set":[{"x":-128,"y":1},{"x":127,"y":{"#bigint":"9223372036854775807"}}]}', '"pts":[{"x":-128,"y":1}]', "expected set")
        decode_case("G1m", "rich_variant_extra_key", '"tag":"Move","value":{"#tup":[11,22]}', '"tag":"Move","value":{"#tup":[11,22]},"extra":1', "Unexpected_Field")
        decode_case("G1n", "rich_list_elem_type", "[1,2,3]", '[1,"2",3]', "expected integer")
        decode_case("G1o", "rich_list_for_tuple", '{"#tup":["t",5]}', '["t",5]', "expected tuple")
        decode_case("G1p", "rich_tuple_for_list", '"value":[{"x":1,"y":2}]', '"value":{"#tup":[{"x":1,"y":2}]}', "expected list")
        decode_case("G1q", "rich_map_key_type", '[[1,{"#set":[{"#tup":[1,"a"]}', '[["1",{"#set":[{"#tup":[1,"a"]}', "expected integer")
        decode_case("G1r", "rich_bool_as_int", '{"#tup":[true,', '{"#tup":[1,', "expected bool")
        decode_case("G1s", "rich_missing_var", '"small":255,', "", "Missing_Field")
        decode_case("G1t", "rich_extra_var", '"small":255,', '"small":255,"ghost":0,', "Unexpected_Field")
        decode_case("G1u", "rich_wrapped_extra", '{"x":3,"y":4}', '{"x":3,"y":4,"z":5}', "Unexpected_Field")
        decode_case("G1v", "rich_record_for_tuple", '"value":{"#tup":[11,22]}', '"value":{"0":11,"1":22}', "expected tuple")

    # G2: a user type named like a synthesized anonymous record.
    codegen_sandbox("collide", "collide.qnt", '{"spec":"collide.qnt","package":"main","prefix":"collide","action":{"vars":["op"]}}')
    if G.status != 0:
        if grep(r"Rec_0|collid|conflict|reserved|clash", G.out, re.IGNORECASE):
            pass_("G2", f"codegen refuses the colliding type name: {G.out}")
        else:
            broken("G2", f"codegen failed on collide.qnt for another reason: {G.out}")
    else:
        fx("collide_ok", '{"vars":["a","b","op"],"states":[{"a":{"x":1},"b":{"p":2,"q":3},"op":"init"}]}')
        if not odin_build(TMP / "cg" / "collide", TMP / "collide_runner", TMP / "build.collide.log"):
            defect("G2", "codegen exits 0 on a type-name collision (user type Rec_0 vs synthesized Rec_0) and emits Odin that does not compile")
            indent(head((TMP / "build.collide.log").read_text(encoding="utf-8"), 8))
        else:
            run_r([TMP / "collide_runner", TMP / "fx" / "collide_ok.json"])
            if R.status == 0 and "x = 1" in R.out and "q = 3" in R.out:
                pass_("G2", "colliding type names are kept apart")
            else:
                defect("G2", "codegen silently merges the user type Rec_0 with its synthesized anonymous record Rec_0 (Map overwrite, exit 0); the generated decoder then rejects every valid trace")
                emit('        expected: codegen error, or decoders that accept {"a":{"x":1},"b":{"p":2,"q":3}}')
                indent(head(R.out, 4))
                indent(grep_n("Rec_0 ::", TMP / "cg" / "collide" / "collide_types.gen.odin", after=3))

    # G3: an int_types key that matches nothing (typo) is silently ignored.
    codegen_sandbox("typo", "rich.qnt", '{"spec":"rich.qnt","module":"rich","package":"main","prefix":"rich","action":{"var":"last"},"int_types":{"Expected.smal":"u8","Point.x":"i8"}}')
    typo_types = TMP / "cg" / "typo" / "rich_types.gen.odin"
    if G.status != 0 and "smal" in G.out:
        pass_("G3", f"unknown int_types key is rejected: {G.out}")
    elif G.status != 0:
        broken("G3", f"codegen failed for another reason: {G.out}")
    elif typo_types.exists() and grep(r"small: +u8", typo_types.read_text(encoding="utf-8", errors="replace")):
        broken("G3", "typo key unexpectedly applied")
    else:
        defect("G3", 'codegen silently ignores an int_types key that matches no path (typo "Expected.smal"): the field falls back to i64 and the intended u8 range check is never generated')
        if typo_types.exists():
            indent(grep_n("small", typo_types))


def summarize() -> int:
    np_, nd, nb = len(PASS_IDS), len(DEFECT_IDS), len(BROKEN_IDS)
    emit()
    emit("== summary ==")
    emit(f"pass={np_} defect={nd} broken={nb}")
    if nd > 0:
        emit("defects: " + " ".join(DEFECT_IDS) + " ")
    if nb > 0:
        emit("broken:  " + " ".join(BROKEN_IDS) + " ")
    status = 0
    if nd > 0:
        status = 1
    if nb > 0 or np_ == 0:
        status = 2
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
