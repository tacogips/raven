"""Regression tests for the Python ports of the former .mjs / Perl helpers.

    mise exec -- python tests/port_regression.py [--lean] [--quint]

Hermetic by default: Python 3.13 stdlib only, argument-array subprocesses, no
shell, and no dependency on the JavaScript or Perl originals. Expected values
were taken from the originals while they still existed (see
impl-plans/port-audit.md) and are pinned here as literals and digests.

  --lean   also run lean-odin/audit_axioms.py on the negative fixtures (real Lean)
  --quint  also run quint-odin/codegen.py check on the checked-in manifests

Checks whose name starts with a finding id ([F1]...) assert a check of the
original that the port weakened; they fail until the port is fixed.
Exit status: 0 all checks pass, 1 otherwise.
"""

from __future__ import annotations

import contextlib
import hashlib
import importlib.util
import io
import json
import os
from unittest.mock import patch
import shutil
import subprocess
import sys
import tempfile
import types
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PY = sys.executable
T = ROOT / "tests"
DIFF = T / "adversarial/itf/diff.py"
Q2L = T / "adversarial/lean/q2l.py"
TOOLS = T / "adversarial/bridge/tools.py"
PORTS = [
    DIFF, Q2L, TOOLS, T / "lean_error_theorems.py", T / "replace_once.py", T / "tamper_kv.py", T / "rl_mutate.py",
    ROOT / "lean-odin/audit_axioms.py", ROOT / "lean-odin/bindings.py",
    ROOT / "quint-odin/codegen.py", ROOT / "quint-odin/shrink.py",
]

# Digests of files the JavaScript/Perl originals produced or embedded.
SHA_JSON_CASES = "41584e9dbf1b6849ca9a03258a8490c4d6282f2baa58b070d01a741b3d1dcba6"  # node diff.mjs gen
SHA_INT_CASES = "159ab9a1a619db1c9dfac9a081d76ba80b9343a4fade02c097164a06fb158df6"  # node diff.mjs gen
SHA_Q2L_HEADER = "6214acfa90ed0a590247d75839d3964fb77818edc27dbbca88ec3f773dd9931e"  # heredoc of q2l.pl
SHA_AUDIT_LEAN = "194e3860c2dccc7de8fca722dccbb2463fec8949189437e062ce4906cbbb1da2"  # reviewed kernel and dependency audit

passed = 0
failed: list[str] = []


def check(name: str, cond: object, detail: object = "") -> None:
    global passed
    if cond:
        passed += 1
        return
    failed.append(name)
    text = str(detail)
    print(f"FAIL {name}" + (f"\n     {text[:600]}" if text else ""), flush=True)


def run(argv: list, stdin: bytes | None = None, cwd: Path | None = None, env: dict | None = None):
    p = subprocess.run([str(a) for a in argv], input=stdin, capture_output=True, cwd=cwd or ROOT, env=env, timeout=900)
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def load(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def call(fn, *args):
    """Call an in-process entry point; returns (status, stdout, stderr). An
    exception other than SystemExit is reported as the status string."""
    out, err = io.StringIO(), io.StringIO()
    status: object = 0
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        try:
            r = fn(*args)
            status = r if isinstance(r, int) else 0
        except SystemExit as exc:
            status = exc.code if isinstance(exc.code, int) else (0 if exc.code is None else 1)
        except Exception as exc:  # noqa: BLE001 - the message is what the test inspects
            status = f"{type(exc).__name__}: {exc}"
    return status, out.getvalue(), err.getvalue()


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def write(path: Path, data: str | bytes) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode("utf-8"))
    return path


def compact(value) -> bytes:
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


@contextlib.contextmanager
def cwd(path: Path):
    old = os.getcwd()
    os.chdir(path)
    try:
        yield
    finally:
        os.chdir(old)


# ---------------------------------------------------------------- static rules
def t_static() -> None:
    for port in PORTS:
        text = port.read_text(encoding="utf-8")
        rel = port.relative_to(ROOT)
        check(f"static {rel}: no shell=True", "shell=True" not in text)
        check(f"static {rel}: no os.system/popen", "os.system" not in text and "os.popen" not in text)
        for token in ('"node"', "'node'", '"perl"', "'perl'", ".mjs\"", ".pl\""):
            check(f"static {rel}: does not invoke {token}", token not in text)


# ------------------------------------------------------- itf differential oracle
def int_reference(ty: str, text: str) -> str:
    """Independent restatement of the Big_Int expectation."""
    body = text[1:] if text.startswith("-") else text
    canonical = (
        body != "" and all(ch in "0123456789" for ch in body)
        and not (len(body) > 1 and body[0] == "0") and text != "-0"
    )
    if not canonical:
        return "fail"
    if ty == "valid":
        return "ok 1"
    bits = {"i8": 8, "i16": 16, "i32": 32, "i64": 64, "int": 64, "i128": 128,
            "u8": 8, "u16": 16, "u32": 32, "u64": 64, "uint": 64}[ty]
    lo, hi = (0, 2**bits - 1) if ty.startswith("u") else (-(2 ** (bits - 1)), 2 ** (bits - 1) - 1)
    value = int(text)
    return f"ok {value}" if lo <= value <= hi else "fail"


def t_diff(tmp: Path) -> None:
    d = load("port_diff", DIFF)
    gen = tmp / "diff"
    code, out, err = run([PY, DIFF, "gen", gen])
    check("diff gen: exit 0", code == 0, err)
    check("diff gen: summary line", out == "generated 3116 JSON cases (110 hand-written with exact error kinds) and 1320 integer cases\n", out)
    check("diff gen: json.cases identical to the JavaScript corpus", sha((gen / "json.cases").read_bytes()) == SHA_JSON_CASES)
    check("diff gen: int.cases identical to the JavaScript corpus", sha((gen / "int.cases").read_bytes()) == SHA_INT_CASES)

    jc, ic = d.json_cases(), d.int_cases()
    try:
        wants = [d.oracle(c["doc"], i) for i, c in enumerate(jc)]
    except d.OracleError as exc:
        check("diff oracle: reference and standard parser agree on the corpus", False, exc)
        return
    accepted = sum(w.startswith("A") for w in wants)
    check("diff oracle: accepts 331, rejects 2785 (as the JavaScript oracle)", (accepted, len(wants) - accepted) == (331, 2785), accepted)
    check("diff oracle: hand-written verdicts match the reference",
          all((c["hand"] == "A") == w.startswith("A") for c, w in zip(jc, wants) if c["hand"] is not None))
    check("diff oracle: every hand-written rejection names an error kind",
          all(e in ("A", "Duplicate_Key", "Bad_Number", "Bad_Escape", "Bad_Utf8", "Syntax", "Trailing_Data", "Depth") for _, e in d.HAND))
    check("diff int: expectation equals an independent restatement",
          all(d.int_expect(t, s) == int_reference(t, s) for t, s in ic))

    # The cross-check must still catch a wrong reference. Each pair is a document
    # and the tree a buggy reference could return for it.
    buggy = [
        (b"NaN", ("n",)), (b"Infinity", ("i", "0")), (b"-Infinity", ("i", "0")), (b"01", ("i", "1")),
        (b"[1,]", ("a", [("i", "1")])), (b'"\xc0\x80"', ("s", "00")), (b'"\xed\xa0\x80"', ("s", "eda080")),
        (b"-0", ("i", "-0")), (b"1.0", ("i", "1")), (b"1e3", ("i", "1000")), (b"\xef\xbb\xbf[]", ("a", [])),
        (b'{"a":1,"a":2}', ("o", [("61", ("i", "1"))])), (b"true", ("b", False)), (b"null", ("b", False)),
        (b"12345678901234567890123", ("i", "12345678901234567890124")), (b'"a"', ("s", "62")), (b"[1,2]", ("a", [("i", "1")])),
    ]
    original = d.ref_parse
    try:
        for doc, tree in buggy:
            d.ref_parse = lambda _doc, tree=tree: tree
            try:
                d.oracle(doc, 0)
                caught = False
            except d.OracleError:
                caught = True
            check(f"diff oracle: cross-check catches a reference accepting {doc!r} as {tree!r}", caught)
    finally:
        d.ref_parse = original

    # check mode, driven by a synthetic probe output that is correct everywhere.
    good_json = [w if w.startswith("A") else "R " + (c["hand"] if c["hand"] not in (None, "A") else "Syntax") for c, w in zip(jc, wants)]
    good_int = [d.int_expect(t, s) for t, s in ic]
    first_a = next(i for i, w in enumerate(wants) if w.startswith("A"))
    first_r = next(i for i, c in enumerate(jc) if c["hand"] is None and not wants[i].startswith("A"))
    first_ok = next(i for i, w in enumerate(good_int) if w != "fail")
    first_fail = next(i for i, w in enumerate(good_int) if w == "fail")

    def probe(name: str, jl: list[str] | None, il: list[str] | None):
        directory = tmp / f"check_{name}"
        directory.mkdir()
        if jl is not None:
            write(directory / "json.out", "".join(x + "\n" for x in jl))
        if il is not None:
            write(directory / "int.out", "".join(x + "\n" for x in il))
        return run([PY, DIFF, "check", directory])

    def edit(lines: list[str], index: int, value: str) -> list[str]:
        return lines[:index] + [value] + lines[index + 1:]

    code, out, err = probe("good", good_json, good_int)
    check("diff check: a correct probe passes", code == 0, out[-300:] + err)
    check("diff check: summary line",
          out == "json: 3116 cases (oracle accepts 331, rejects 2785); int: 1320 cases (ok 524, fail 796); mismatches 0\n", out[-300:])
    wrong = [
        ("accepted value altered", edit(good_json, first_a, good_json[first_a] + "x"), good_int, f"JSON MISMATCH case {first_a}:"),
        ("accepted document rejected", edit(good_json, first_a, "R Syntax"), good_int, f"JSON MISMATCH case {first_a}:"),
        ("rejected document accepted", edit(good_json, first_r, "A n"), good_int, f"JSON MISMATCH case {first_r}:"),
        ("rejection without a kind", edit(good_json, first_r, "R"), good_int, f"JSON MISMATCH case {first_r}:"),
        ("wrong error kind on a hand-written case", edit(good_json, 0, "R Syntax"), good_int, "  expected R Duplicate_Key"),
        ("integer value off by one", good_json, edit(good_int, first_ok, "ok 2" if good_int[first_ok] != "ok 2" else "ok 3"), "INT MISMATCH"),
        ("integer failure reported ok", good_json, edit(good_int, first_fail, "ok 1"), "INT MISMATCH"),
        ("integer success reported fail", good_json, edit(good_int, first_ok, "fail"), "INT MISMATCH"),
    ]
    for name, jl, il, needle in wrong:
        code, out, err = probe(name.replace(" ", "_"), jl, il)
        check(f"diff check: {name} -> exit 1", code == 1 and needle in out and out.rstrip().endswith("mismatches 1"), (code, out[-300:], err))
    for name, jl, il in [("truncated json.out", good_json[:-1], good_int), ("truncated int.out", good_json, good_int[:-1]),
                         ("extra line", good_json + ["A n"], good_int), ("missing int.out", good_json, None)]:
        code, out, err = probe(name.replace(" ", "_").replace(".", "_"), jl, il)
        check(f"diff check: {name} -> exit 2 (harness error, not a pass)", code == 2 and err.strip() != "", (code, out[-200:], err))
    check("diff: usage -> exit 2", run([PY, DIFF])[0] == 2 and run([PY, DIFF, "bogus", tmp])[0] == 2 and run([PY, DIFF, "check"])[0] == 2)


# ----------------------------------------------------------------------- q2l
Q2L_TABLE = (
    "f(1, -2, true, { a: 3, b: { c: false } }, Color_Red, lean:(x + 1))\t{ fault: false, ret: 5 }\n"
    "g(0)\t{ fault: false, st: { n: 1 } }\n"
    "h(1, 2)\t{ fault: false, ret: Mode_On, st: { n: 2, é: 3 } }\n"
    "k(1).fault\ttrue\n"
    "k(2).fault\tfalse\n"
    "éname(7)\t{ fault: false, ret: true }\n"
    "z()\t{ fault: false, ret: -1 }"
)
Q2L_CHECKS = (  # printed by q2l.pl for Q2L_TABLE
    "#eval chk 1 (NS.f (1) (-2) true { a := (3), b := { c := false } } .Red (x + 1)) ((5))\n"
    "#eval chk 2 (NS.g (0)) ({ n := (1) })\n"
    "#eval chk 3 (NS.h (1) (2)) (({ n := (2), «é» := (3) }, .On))\n"
    "#eval chkFault 4 (NS.k (1))\n"
    "#eval chkNoFault 5 (NS.k (2))\n"
    "#eval chk 6 (NS.«éname» (7)) (true)\n"
    "#eval chk 7 (NS.z) ((-1))\n"
)


def t_q2l() -> None:
    header_file = Q2L.with_name("CheckHeader.lean.in")
    check("q2l: CheckHeader.lean.in exists next to q2l.py", header_file.is_file())
    header = header_file.read_bytes() if header_file.is_file() else b""
    check("q2l: header identical to the q2l.pl heredoc", sha(header) == SHA_Q2L_HEADER)
    env = dict(os.environ, PYTHONIOENCODING="utf-8")
    code, out, err = run([PY, Q2L, "NS"], Q2L_TABLE.encode("utf-8"), env=env)
    check("q2l: table converts", code == 0 and err == "", (code, err))
    check("q2l: output is header + the q2l.pl checks", out.encode("utf-8") == header + Q2L_CHECKS.encode("utf-8"), out[len(header.decode()):])
    check("q2l: one check per row after the header (run.sh maps Lean errors by line)",
          out.split("-- END OF HEADER\n")[-1].count("\n") == Q2L_TABLE.count("\n") + 1)
    code, out, err = run([PY, Q2L, "NS"], b"", env=env)
    check("q2l: empty table prints only the header", code == 0 and out.encode("utf-8") == header)
    code, out, err = run([PY, Q2L], b"", env=env)
    check("q2l: missing namespace fails with usage and no output", code != 0 and out == "" and "usage: q2l.py NAMESPACE" in err, (code, out, err))

    ok_row = "f(1)\t{ fault: false, ret: 1 }\n"
    malformed = [  # every one of these makes q2l.pl die
        ("not a call", "not a call\t{}\n", "not a call"),
        ("unknown value", "f(zz)\t{ fault: false, ret: 1 }\n", "cannot convert value"),
        ("no fault field", "f(1)\t{ ret: 1 }\n", ""),
        ("fault: true on a value row", "f(1)\t{ fault: true, ret: 1 }\n", ""),
        ("neither ret nor st", "f(1)\t{ fault: false }\n", ""),
        ("expected value is not a record", "f(1)\t5\n", ""),
        ("field without a value", "f(1)\t{ fault: false, ret }\n", ""),
        ("empty argument", "f(1,,2)\t{ fault: false, ret: 1 }\n", ""),
        ("missing expected column", "f(1)\n", ""),
        ("empty line", "\n", ""),
        ("float literal", "f(1.5)\t{ fault: false, ret: 1 }\n", "cannot convert value"),
        ("lowercase enum type", "f(color_Red)\t{ fault: false, ret: 1 }\n", "cannot convert value"),
        ("unterminated record", "f({ a: 1)\t{ fault: false, ret: 1 }\n", ""),
        ("[F1] nested record key with whitespace", "f({ a b: 1 })\t{ fault: false, ret: 1 }\n", ""),
        ("[F1] nested record with an empty key", "f({ : 1 })\t{ fault: false, ret: 1 }\n", ""),
        ("[F2] no-break space inside an argument", "f(1" + chr(160) + ")\t{ fault: false, ret: 1 }\n", ""),
    ]
    for name, row, needle in malformed:
        code, out, err = run([PY, Q2L, "NS"], (ok_row + row).encode("utf-8"), env=env)
        tail = out.split("-- END OF HEADER\n")[-1]
        check(f"q2l: {name} fails the table", code != 0 and needle in err, (code, tail, err))
        check(f"q2l: {name} emits no check for the bad row", tail == "#eval chk 1 (NS.f (1)) ((1))\n", tail)
        check(f"q2l: {name} names the line", code == 0 or "line 2" in err, err)


# ------------------------------------------------------------- replace_once
def t_replace_once(tmp: Path) -> None:
    script = T / "replace_once.py"
    src = write(tmp / "ro_in.txt", "alpha beta gamma beta $& é\n")
    out = tmp / "ro_out.txt"

    def go(frm: str, to: str, source: Path = src):
        out.unlink(missing_ok=True)
        code, _, err = run([PY, script, source, out, frm, to])
        return code, (out.read_bytes() if out.exists() else None), err

    check("replace_once: single occurrence is replaced literally", go("alpha", "x$&y")[:2] == (0, "x$&y beta gamma beta $& é\n".encode()))
    check("replace_once: '$&' in FROM is literal", go("$&", "[$1]")[:2] == (0, "alpha beta gamma beta [$1] é\n".encode()))
    check("replace_once: empty TO deletes", go("gamma ", "")[:2] == (0, "alpha beta beta $& é\n".encode()))
    code, data, err = go("beta", "z")
    check("replace_once: two occurrences -> exit 1, no output", (code, data) == (1, None) and 'exactly one occurrence of "beta"' in err and "found 2" in err, err)
    code, data, err = go("delta", "z")
    check("replace_once: no occurrence -> exit 1, no output", (code, data) == (1, None) and "found 0" in err, err)
    check("replace_once: missing arguments -> exit 2", run([PY, script, src])[0] == 2 and run([PY, script, src, out, "a"])[0] == 2)
    check("replace_once: missing input fails", go("a", "b", tmp / "absent.txt")[0] != 0)
    for name, text in [("empty file", ""), ("two-character file", "ab"), ("ordinary file", "alpha")]:
        code, data, _ = go("", "X", write(tmp / "ro_edge.txt", text))
        check(f"[F3] replace_once: empty FROM is refused ({name})", code != 0 and data is None, (code, data))


# ----------------------------------------------------------------- tamper_kv
def t_tamper_kv(tmp: Path) -> None:
    script = T / "tamper_kv.py"
    trace = {"states": [{"clock": 0, "last": {"tag": "Init"}},
                        {"clock": {"#bigint": "1"}, "last": {"tag": "Put", "value": 1}},
                        {"clock": {"#bigint": "2"}, "last": {"tag": "Tick", "value": {"#bigint": "1"}}}]}
    src = write(tmp / "kv.json", json.dumps(trace, indent=2))
    out = tmp / "kv_out.json"

    def go(source: Path, *mode: str):
        out.unlink(missing_ok=True)
        code, stdout, err = run([PY, script, source, out, *mode])
        return code, stdout, (out.read_bytes() if out.exists() else None), err

    want = json.loads(json.dumps(trace))
    want["states"][2]["last"]["value"] = {"#bigint": "9"}
    check("tamper_kv reject: first Tick after the initial state", go(src, "reject")[:3] == (0, "tampered state 2 (reject)\n", compact(want)))
    want = json.loads(json.dumps(trace))
    want["states"][1]["last"]["tag"] = "Bogus"
    check("tamper_kv decode: state 1 gets an unknown tag", go(src, "decode")[:3] == (0, "tampered state 1 (decode)\n", compact(want)))
    want = json.loads(json.dumps(trace))
    want["states"][1]["clock"] = {"#bigint": "5"}
    check("tamper_kv state: state 1 gets a wrong clock", go(src, "state")[:3] == (0, "tampered state 1 (state)\n", compact(want)))
    for name, source, mode in [
        ("unknown mode", src, ["other"]), ("missing mode", src, []),
        ("reject without a Tick", write(tmp / "kv_notick.json", '{"states":[{"last":{"tag":"Tick"}},{"last":{"tag":"Put"}}]}'), ["reject"]),
        ("decode with a single state", write(tmp / "kv_one.json", '{"states":[{"last":{"tag":"Init"}}]}'), ["decode"]),
        ("state with a single state", write(tmp / "kv_one.json", '{"states":[{"last":{"tag":"Init"}}]}'), ["state"]),
        ("decode without last", write(tmp / "kv_nolast.json", '{"states":[{},{}]}'), ["decode"]),
        ("not JSON", write(tmp / "kv_bad.json", '{"states":[{},{}],}'), ["state"]),
        ("no states", write(tmp / "kv_nostates.json", "{}"), ["state"]),
        ("missing input", tmp / "absent.json", ["state"]),
        ("[F6] NaN in the trace (not JSON)", write(tmp / "kv_nan.json", '{"states":[{"clock":NaN},{"clock":1,"last":{"tag":"Tick"}}]}'), ["state"]),
    ]:
        code, stdout, data, err = go(source, *mode)
        check(f"tamper_kv: {name} -> failure, nothing written", code != 0 and data is None and stdout == "", (code, stdout, data, err))


# ------------------------------------------------------------- bridge tools
def t_tools(tmp: Path) -> None:
    trace = {"states": [{"a": 1, "x": {"#bigint": "5"}}, {"a": 2, "x": 7, "y": "s"}, {"a": {"#bigint": "1180591620717411303424"}}]}
    tr = write(tmp / "tr.json", json.dumps(trace))
    txt = write(tmp / "tools_in.txt", "line1\nMARK\nline3 foo\nline4 foo\n")
    out = tmp / "tools_out"

    def go(mode: str, source: Path, *rest: str):
        out.unlink(missing_ok=True)
        code, stdout, err = run([PY, TOOLS, mode, source, out, *rest])
        return code, (out.read_bytes() if out.exists() else None), err, stdout

    def perturbed(state: int, field: str, value: str) -> bytes:
        want = json.loads(json.dumps(trace))
        want["states"][state][field] = {"#bigint": value}
        return compact(want)

    check("tools cut: keeps the text before the marker line", go("cut", txt, "MARK")[:2] == (0, b"line1\n"))
    check("tools cut: marker must be a whole line", go("cut", txt, "MAR")[:2] == (3, None) and go("cut", txt, "line1")[:2] == (3, None))
    check("tools subst: literal single replacement", go("subst", txt, "line1", "LINE$&")[:2] == (0, b"LINE$&\nMARK\nline3 foo\nline4 foo\n"))
    code, data, err, _ = go("subst", txt, "foo", "bar")
    check("tools subst: two occurrences -> exit 3", (code, data) == (3, None) and "expected exactly one 'foo'" in err, err)
    check("tools subst: no occurrence -> exit 3", go("subst", txt, "zzz", "bar")[:2] == (3, None))
    check("tools subst: empty FROM is refused", go("subst", txt, "", "bar")[0] != 0 and not out.exists())
    check("tools perturb: plain integer", go("perturb", tr, "0", "a")[:2] == (0, perturbed(0, "a", "2")))
    check("tools perturb: #bigint", go("perturb", tr, "0", "x")[:2] == (0, perturbed(0, "x", "6")))
    check("tools perturb: last state, beyond 2^64, exact", go("perturb", tr, "last", "a")[:2] == (0, perturbed(2, "a", "1180591620717411303425")))
    for name, state, field in [("missing field", "2", "y"), ("state out of range", "9", "a"), ("negative state", "-1", "a"), ("non-numeric state", "x", "a")]:
        code, data, err, _ = go("perturb", tr, state, field)
        check(f"tools perturb: {name} -> exit 3", (code, data) == (3, None) and f"no field {field} in state {state}" in err, (code, err))
    check("tools perturb: string field is refused", go("perturb", tr, "1", "y")[0] != 0 and not out.exists())
    check("[F5] tools perturb: state index '0_1' is not a number", go("perturb", tr, "0_1", "a")[:2] == (3, None))
    fl = write(tmp / "tr_float.json", '{"states":[{"x":0},{"x":1.5}]}')
    check("[F4] tools perturb: a non-integer field is refused", go("perturb", fl, "1", "x")[0] != 0 and not out.exists(), out.read_bytes() if out.exists() else "")
    us = write(tmp / "tr_us.json", '{"states":[{"x":0},{"x":"1_0"}]}')
    check("[F5] tools perturb: the string '1_0' is not an integer", go("perturb", us, "1", "x")[0] != 0 and not out.exists(), out.read_bytes() if out.exists() else "")
    nan = write(tmp / "tr_nan.json", '{"states":[{"x":0},{"x":1,"y":NaN}]}')
    check("[F6] tools perturb: NaN in the trace (not JSON) is refused", go("perturb", nan, "1", "x")[0] != 0 and not out.exists())
    check("[F6] tools nonrecord: NaN in the trace (not JSON) is refused", go("nonrecord", nan)[0] != 0 and not out.exists())
    want = json.loads(json.dumps(trace))
    want["states"][1] = {"#set": []}
    check("tools nonrecord: state 1 becomes a set", go("nonrecord", tr)[:2] == (0, compact(want)))
    check("tools nonrecord: needs two states", go("nonrecord", write(tmp / "tr_one.json", '{"states":[{}]}'))[:2] == (3, None))
    code, stdout, _ = run([PY, TOOLS, "states", tr])
    check("tools states: prints the count", (code, stdout) == (0, "3\n"))
    code, data, err, _ = go("bogus", txt)
    check("tools: unknown mode -> exit 3", (code, data) == (3, None) and "unknown mode bogus" in err)
    check("tools: missing input fails", run([PY, TOOLS, "states", tmp / "absent.json"])[0] != 0 and run([PY, TOOLS])[0] != 0)


# ----------------------------------------------------------------- rl_mutate
def t_rl_mutate(tmp: Path) -> None:
    script = T / "rl_mutate.py"
    out = tmp / "rl_out.json"

    def quint(trace_text: str):
        src = write(tmp / "rl_in.json", trace_text)
        out.unlink(missing_ok=True)
        code, stdout, err = run([PY, script, "quint", src, out])
        return code, stdout, (out.read_bytes() if out.exists() else None), err

    def states(*consumed) -> str:
        rows = [{"consumed": 0, "last_kind": "init"}] + [{"consumed": c, "last_kind": k} for c, k in consumed]
        return json.dumps({"states": rows})

    def expect(index: int, value, *consumed) -> bytes:
        doc = json.loads(states(*consumed))
        doc["states"][index]["consumed"] = value
        return compact(doc)

    rows = ((3, "refill"), (3, "consume"), (9, "consume"))
    check("rl_mutate quint: first Consume after the initial state gains 1", quint(states(*rows))[:3] == (0, "perturbed state 2\n", expect(2, 4, *rows)))
    rows = (({"#bigint": "9007199254740990"}, "consume"),)
    check("rl_mutate quint: #bigint below 2^53 becomes a number", quint(states(*rows))[:3] == (0, "perturbed state 1\n", expect(1, 9007199254740991, *rows)))
    rows = (({"#bigint": "9007199254740991"}, "consume"),)
    check("rl_mutate quint: 2^53 stays a #bigint", quint(states(*rows))[:3] == (0, "perturbed state 1\n", expect(1, {"#bigint": "9007199254740992"}, *rows)))
    code, stdout, data, err = quint('{"states":[{"consumed":1,"last_kind":"consume"},{"consumed":1,"last_kind":"refill"}]}')
    check("rl_mutate quint: a Consume only in the initial state -> exit 1", (code, data) == (1, None) and "no Consume step" in err, err)
    for name, text in [("missing consumed", '{"states":[{},{"last_kind":"consume"}]}'),
                       ("null consumed", '{"states":[{},{"last_kind":"consume","consumed":null}]}'),
                       ("not JSON", '{"states":[{},{"last_kind":"consume","consumed":1},]}'),
                       ("[F4] non-integer consumed", '{"states":[{},{"last_kind":"consume","consumed":1.5}]}'),
                       ("[F5] consumed is the string '1_0'", '{"states":[{},{"last_kind":"consume","consumed":"1_0"}]}'),
                       ("[F6] NaN in the trace (not JSON)", '{"states":[{"x":NaN},{"last_kind":"consume","consumed":1}]}')]:
        code, stdout, data, err = quint(text)
        check(f"rl_mutate quint: {name} -> failure, nothing written", code != 0 and data is None, (code, data, err[-200:]))
    check("rl_mutate: unknown mode -> exit 1", run([PY, script, "bogus"])[0] == 1 and run([PY, script])[0] == 1)

    line, mutated = "if cost ≤ s.tokens then", "if cost < s.tokens then"
    head = f"def step :=\n  {line} 1 else 0"
    tail = f"\n-- PROOFS\ntheorem t : True := trivial\n-- {line}\n"
    work = tmp / "rl_lean"

    def lean(mode: str, source: str | None):
        shutil.rmtree(work, ignore_errors=True)
        work.mkdir()
        if source is not None:
            write(work / "proofs/RateLimiter.lean", source)
        code, _, err = run([PY, script, mode, "Mutant.lean"], cwd=work)
        produced = work / "Mutant.lean"
        return code, (produced.read_text(encoding="utf-8") if produced.exists() else None), err

    check("rl_mutate lean-full: semantics mutated, proofs kept", lean("lean-full", head + tail)[:2] == (0, head.replace(line, mutated) + tail))
    check("rl_mutate lean-semantics: cut at the PROOFS marker",
          lean("lean-semantics", head + tail)[:2] == (0, head.replace(line, mutated) + "\ntheorem mutant_placeholder : True := trivial\n"))
    for mode in ("lean-full", "lean-semantics"):
        for name, source, needle in [
            ("PROOFS marker missing", head + "\n", "PROOFS marker missing"),
            ("mutated line absent before the marker", "def step := 1" + tail, "exactly one occurrence"),
            ("mutated line twice before the marker", head + "\n" + head + tail, "exactly one occurrence"),
        ]:
            code, produced, err = lean(mode, source)
            check(f"rl_mutate {mode}: {name} -> exit 1, nothing written", (code, produced) == (1, None) and needle in err, (code, err))
        check(f"rl_mutate {mode}: missing proofs/RateLimiter.lean fails", lean(mode, None)[0] != 0)


# ------------------------------------------------------- lean_error_theorems
def t_lean_error_theorems(tmp: Path) -> None:
    script = T / "lean_error_theorems.py"
    proof = write(tmp / "Proof.lean", "import X\nsome header\ntheorem t1 : True := by\n  trivial\ndef d1 := 1\n"
                                      "lemma l2 (x : Nat) : True := by\n  simp\nstructure S where\n  x : Nat\n  theorem indented : True := trivial\n")
    log = write(tmp / "proof.log",
                "/a/b/Proof.lean:1:0: error: header\n/a/source tree/Proof.lean:4:2: error: boom\n/a/b/Proof.lean:7:1: error: z\n"
                "/a/b/Other.lean:4:2: error: other file\n/a/b/Proof.lean:5:2: warning: w\nProof.lean:10:3: error: struct\n"
                "/a/b/Proof.lean:6:0: error: dup l2\n  /a/b/Proof.lean:5:0: error: indented line is not a diagnostic\n")
    code, out, err = run([PY, script, log, proof])
    check("lean_error_theorems: errors are attributed to their declarations, sorted", (code, out, err) == (0, "(header)\nS\nl2\nt1\n", ""), (code, out, err))
    code, out, _ = run([PY, script, write(tmp / "clean.log", "/a/b/Proof.lean:5:2: warning: w\n"), proof])
    check("lean_error_theorems: a log without errors prints nothing", (code, out) == (0, ""))
    check("lean_error_theorems: missing arguments -> exit 2", run([PY, script, log])[0] == 2 and run([PY, script])[0] == 2)
    check("lean_error_theorems: missing files fail", run([PY, script, tmp / "absent.log", proof])[0] != 0 and run([PY, script, log, tmp / "Absent.lean"])[0] != 0)


# ------------------------------------------------------------------ bindings
def t_bindings(tmp: Path) -> None:
    script = ROOT / "lean-odin/bindings.py"
    good_c = ("#include <lean/lean.h>\nLEAN_EXPORT uint8_t raven_add8(uint8_t, uint8_t);\nLEAN_EXPORT uint32_t raven_neg(uint32_t);\n"
              "LEAN_EXPORT uint8_t raven_is_ok(uint64_t);\nLEAN_EXPORT uint8_t raven_add8(uint8_t x_1, uint8_t x_2) {\n}\n")
    good = [{"export": "raven_neg", "lean": "M.neg", "params": ["Int32"], "result": "Int32"},
            {"export": "raven_add8", "lean": "M.add8", "params": ["UInt8", "UInt8"], "result": "UInt8"},
            {"export": "raven_is_ok", "lean": "M.isOk", "params": ["UInt64"], "result": "Bool"}]

    def go(c_text: str, exports, *names: str):
        c_file = write(tmp / "Module.c", c_text)
        e_file = write(tmp / "exports.json", json.dumps(exports))
        return run([PY, script, c_file, e_file, *names])

    def edited(index: int, **changes):
        rows = json.loads(json.dumps(good))
        rows[index].update(changes)
        return rows

    code, out, err = go(good_c, good)
    check("bindings: agreeing sources generate", code == 0 and err == "", (code, err))
    for needle in [
        "// Generated by raven-lean bindings from exports.json and the Lean C output. DO NOT EDIT.\n",
        "package lean_odin\n", 'foreign import verified "system:raven"\n',
        '    @(link_name = "raven_initialize_raven") raven_initialize :: proc "c" () -> i32 ---\n',
        '    @(private, link_name = "raven_neg") c_raven_neg :: proc "c" (a0: u32) -> u32 ---\n',
        "// Lean: M.add8 : UInt8 -> UInt8 -> UInt8\nraven_add8 :: proc(a0: u8, a1: u8) -> u8 {\n",
        'raven_neg :: proc(a0: i32) -> i32 {\n    require_initialized("raven_neg")\n    r := c_raven_neg(transmute(u32)a0)\n    return transmute(i32)r\n}',
        'raven_is_ok :: proc(a0: u64) -> bool {\n    require_initialized("raven_is_ok")\n    r := c_raven_is_ok(a0)\n'
        '    if r > 1 { fmt.panicf("lean-odin: raven_is_ok returned %d, which is not a Lean Bool", r) }\n    return r == 1\n}\n',
    ]:
        check(f"bindings: output contains {needle.splitlines()[0][:60]!r}", needle in out, out)
    check("bindings: exports are emitted in name order", 0 < out.find("c_raven_add8 ::") < out.find("c_raven_is_ok ::") < out.find("c_raven_neg ::"))
    code, out, _ = go(good_c, good, "pkg_x", "Lib9")
    check("bindings: package and library arguments", code == 0 and "package pkg_x\n" in out and 'raven_is_initialized_Lib9") raven_is_initialized' in out)

    refusals = [
        ("C result differs", good_c.replace("uint32_t raven_neg", "uint64_t raven_neg"), good, "result is Lean Int32 (C uint32_t) but the C prototype says uint64_t"),
        ("C parameter differs", good_c.replace("raven_neg(uint32_t)", "raven_neg(uint64_t)"), good, "parameter 0 is Lean Int32 (C uint32_t) but the C prototype says uint64_t"),
        ("arity differs", good_c.replace("raven_neg(uint32_t)", "raven_neg(uint32_t, uint32_t)"), good, "Lean has 1 parameters, C prototype has 2"),
        ("Lean type changed under the same C type", good_c, edited(0, result="UInt64"), "result is Lean UInt64 (C uint64_t) but the C prototype says uint32_t"),
        ("export without a C prototype", good_c.replace("LEAN_EXPORT uint32_t raven_neg(uint32_t);\n", ""), good, "has no LEAN_EXPORT prototype for it"),
        ("C prototype without an export", good_c + "LEAN_EXPORT uint8_t raven_hidden(uint8_t);\n", good, "exports raven_hidden but Lean reports no such @[export]"),
        ("C prototype without an export, CRLF line", good_c + "LEAN_EXPORT uint8_t raven_hidden(uint8_t);\r\n", good, "exports raven_hidden but Lean reports no such @[export]"),
        ("duplicate C prototype", good_c + "LEAN_EXPORT uint32_t raven_neg(uint32_t);\n", good, "duplicate C prototype for raven_neg"),
        ("duplicate export", good_c, good + [good[0]], "duplicate export name 'raven_neg'"),
        ("Nat parameter", good_c, edited(0, params=["Nat"]), "unsupported Lean type 'Nat'"),
        ("Float result", good_c, edited(0, result="Float"), "unsupported Lean type 'Float'"),
        ("JavaScript prototype name as a type", good_c, edited(0, result="constructor"), "unsupported Lean type 'constructor'"),
        ("non-scalar type", good_c, edited(0, params=["?Array UInt8"]), "uses a non-scalar type 'Array UInt8'"),
        ("zero parameters", good_c, edited(0, params=[]), "has no parameters; exports must be functions"),
        ("reserved export name", good_c, edited(0, export="raven_initialize_x"), "is reserved"),
        ("reserved export name (exact)", good_c, edited(0, export="raven_is_initialized"), "is reserved"),
        ("export name outside raven_[a-z0-9_]+", good_c, edited(0, export="Raven_neg"), "must match raven_[a-z0-9_]+"),
        ("export name with a trailing newline", good_c, edited(0, export="raven_neg\n"), "must match raven_[a-z0-9_]+"),
        ("no exports", good_c, [], "module has no @[export] declarations"),
        ("exports is not a list", good_c, {"export": "raven_neg"}, "module has no @[export] declarations"),
    ]
    for name, c_text, exports, needle in refusals:
        code, out, err = go(c_text, exports)
        check(f"bindings: {name} -> exit 1, no bindings", code == 1 and out == "" and needle in err, (code, out[:80], err))
    for name, names in [("package name", ["Bad"]), ("package name with newline", ["pkg\n"]), ("library name", ["pkg", "9x"]), ("empty package", [""])]:
        code, out, err = go(good_c, good, *names)
        check(f"bindings: invalid {name} -> exit 2", code == 2 and out == "", (code, err))
    check("bindings: usage -> exit 2", run([PY, script])[0] == 2 and run([PY, script, tmp / "Module.c"])[0] == 2)


# ------------------------------------------------------------- kernel audit
def t_audit_static(tmp: Path) -> None:
    audit_lean = ROOT / "lean-odin/Audit.lean"
    check("audit: Audit.lean exists next to audit_axioms.py", audit_lean.is_file())
    if audit_lean.is_file():
        check("audit: Audit.lean matches the reviewed dependency audit", sha(audit_lean.read_bytes()) == SHA_AUDIT_LEAN)
    a = load("port_audit", ROOT / "lean-odin/audit_axioms.py")
    check("audit: the audit program is taken from the script's own directory", Path(a.AUDIT_SOURCE) == audit_lean)
    real_run_audit, real_subprocess = a.run_audit, a.subprocess

    def decide(result, *argv):
        a.run_audit = lambda _file, _mode: result
        try:
            return call(a.main, list(argv))
        finally:
            a.run_audit = real_run_audit

    clean = {"mode": "axioms", "declarations": 3, "theorems": 2, "problems": [], "exports": [{"export": "raven_f", "lean": "f", "params": ["UInt8"], "result": "UInt8"}]}
    code, out, err = decide(clean, "axioms", "F.lean")
    check("audit axioms: a clean result passes", (code, out) == (0, "axiom audit ok: F.lean (3 declarations, 2 theorems, only propext/Classical.choice/Quot.sound)\n"), (code, out, err))
    code, out, err = decide(dict(clean, problems=["t depends on sorryAx", "x is a custom axiom"]), "axioms", "F.lean")
    check("audit axioms: any problem fails", code == 1 and out == "" and err == "audit: axiom audit failed:\n  t depends on sorryAx\n  x is a custom axiom\n", (code, out, err))
    code, out, err = decide(dict(clean, theorems=0), "axioms", "F.lean")
    check("audit axioms: zero theorems fails", code == 1 and out == "" and "F.lean declares no theorems; nothing is proved" in err, (code, out, err))
    code, out, err = decide(dict(clean, theorems=0), "defs", "F.lean")
    check("audit defs: zero theorems is accepted", (code, out) == (0, "definition audit ok: F.lean (3 declarations, only propext/Classical.choice/Quot.sound)\n"), (code, out, err))
    code, out, err = decide(dict(clean, problems=["f is marked @[extern]: ..."]), "defs", "F.lean")
    check("audit defs: any problem fails", code == 1 and out == "" and "definition audit failed:\n  f is marked @[extern]" in err, (code, out, err))
    for name, result in [("missing problems", {"declarations": 1, "theorems": 1}), ("missing theorems", {"declarations": 1, "problems": []}), ("null result", None)]:
        code, out, _ = decide(result, "axioms", "F.lean")
        check(f"audit axioms: a result with {name} does not pass", code != 0 and "audit ok" not in out, (code, out))
    exported = tmp / "exports_out.json"
    code, out, err = decide(clean, "exports", "F.lean", str(exported))
    check("audit exports: writes the export table", code == 0 and exported.read_text(encoding="utf-8") == json.dumps(clean["exports"], indent=2) + "\n", (code, err))
    check("audit exports: OUT.json is required", decide(clean, "exports", "F.lean")[0] == 1)
    check("audit: unknown mode fails", decide(clean, "bogus", "F.lean")[0] == 1 and decide(clean, "axioms")[0] == 1 and decide(clean)[0] == 1)

    # run_audit must fail closed whatever Lean does; Lean is replaced by a stub.
    def lean_stub(compile_status: int, make_olean: bool, audit_status: int, result_text: str | None):
        seen = []

        def fake_run(argv, **kwargs):
            seen.append((list(argv), kwargs.get("env", {}).get("LEAN_PATH", "")))
            if argv[1] != "--run":
                if make_olean:
                    Path(argv[argv.index("-o") + 1]).write_bytes(b"olean")
                return types.SimpleNamespace(returncode=compile_status, stdout="compile-out\n", stderr="compile-err\n")
            if result_text is not None:
                Path(argv[-1]).write_text(result_text, encoding="utf-8")
            return types.SimpleNamespace(returncode=audit_status, stdout="audit-out\n", stderr="audit-err\n")

        return fake_run, seen

    work = tmp / "audit_cwd"
    work.mkdir()
    source = write(work / "Input.lean", "theorem t : True := trivial\n")
    with cwd(work):
        for name, stub, needle in [
            ("Lean rejects the file", (1, True, 0, json.dumps(clean)), "Lean failed while compiling Input.lean:\ncompile-out\ncompile-err"),
            ("Lean writes no olean", (0, False, 0, json.dumps(clean)), "Lean failed while compiling"),
            ("the audit program fails", (0, True, 1, json.dumps(clean)), "Lean failed while auditing Input.lean:\naudit-out\naudit-err"),
            ("the audit program writes no result", (0, True, 0, None), "Lean failed while auditing"),
        ]:
            fake, seen = lean_stub(*stub)
            a.subprocess = types.SimpleNamespace(run=fake)
            try:
                code, out, err = call(a.main, ["axioms", "Input.lean"])
            finally:
                a.subprocess = real_subprocess
            check(f"audit run: {name} -> exit 1", code == 1 and out == "" and needle in err, (code, out, err))
        fake, seen = lean_stub(0, True, 0, '{"problems":[],"theorems":1,"declarations":1,"exports":[],}')
        a.subprocess = types.SimpleNamespace(run=fake)
        try:
            code, out, err = call(a.main, ["axioms", "Input.lean"])
        finally:
            a.subprocess = real_subprocess
        check("audit run: an unparseable result file does not pass", code != 0 and "audit ok" not in out, (code, out))
        fake, seen = lean_stub(0, True, 0, json.dumps(clean))
        a.subprocess = types.SimpleNamespace(run=fake)
        try:
            code, out, err = call(a.main, ["axioms", "Input.lean"])
        finally:
            a.subprocess = real_subprocess
        check("audit run: clean stub passes", code == 0, (code, err))
        compile_argv, lean_path = seen[0]
        run_dir = Path(compile_argv[-1]).parent
        check("audit run: warnings are errors, the file is compiled alone as RavenAudited",
              compile_argv[:2] == [os.getenv("RAVEN_TOOL_LEAN") or "lean", "-DwarningAsError=true"] and compile_argv[2] == "--root=" + str(run_dir)
              and Path(compile_argv[-1]).name == "RavenAudited.lean" and compile_argv[3] == "-o", compile_argv)
        check("audit run: the run directory is first on LEAN_PATH", lean_path.split(os.pathsep)[0] == str(run_dir), lean_path)
        audit_argv = seen[1][0]
        check("audit run: the audit program runs over the olean with a result file",
              audit_argv[:2] == [os.getenv("RAVEN_TOOL_LEAN") or "lean", "--run"] and Path(audit_argv[2]) == run_dir / "Audit.lean"
              and audit_argv[3:] == ["axioms", str(run_dir / "RavenAudited.olean"), "RavenAudited", str(run_dir / "result.json")], audit_argv)
        check("audit run: FILE is untouched and the run directory is removed",
              source.read_text() == "theorem t : True := trivial\n" and not run_dir.exists() and list((work / ".raven/audit").iterdir()) == [])

        compiler = "/pinned toolchain/bin/lean"
        fake, seen = lean_stub(0, True, 0, json.dumps(clean))
        with patch.dict(os.environ, RAVEN_TOOL_LEAN=compiler), patch.object(a, "subprocess", types.SimpleNamespace(run=fake)):
            code, out, err = call(a.main, ["axioms", "Input.lean"])
        check("audit run: compile and audit honor the same explicit tool",
              code == 0 and [args[0] for args, _ in seen] == [compiler, compiler], (seen, err))


def t_audit_lean() -> None:
    found = subprocess.run(["mise", "which", "lean"], capture_output=True, text=True, cwd=ROOT)
    lean = found.stdout.strip()
    check("audit --lean: mise provides lean", found.returncode == 0 and lean != "", found.stderr)
    if not lean:
        return
    env = dict(os.environ, PATH=os.path.dirname(lean) + os.pathsep + os.environ.get("PATH", ""))
    script = ROOT / "lean-odin/audit_axioms.py"
    isolated = dict(env, PATH="/no-implicit-lean", RAVEN_TOOL_LEAN=str(Path(lean).resolve()))
    code, out, err = run([PY, script, "axioms", "tests/adversarial/bridge/fixtures/Clean.lean"], env=isolated)
    check("audit --lean: explicit compiler works without lean on PATH",
          code == 0 and "axiom audit ok:" in out, (code, out, err))
    cases = [
        ("axioms", "tests/adversarial/bridge/fixtures/Clean.lean", 0, ["axiom audit ok:", "(2 declarations, 1 theorems,"]),
        ("defs", "tests/adversarial/bridge/fixtures/Clean.lean", 0, ["definition audit ok:"]),
        ("axioms", "tests/lean_negative/CustomAxiom.lean", 1, ["trustMe is a custom axiom", "viaAxiom_wrong depends on trustMe"]),
        ("axioms", "tests/lean_negative/Unfinished.lean", 1, ["Lean failed while compiling", "declaration uses `sorry`"]),
        ("axioms", "tests/lean_negative/FalseTheorem.lean", 1, ["Lean failed while compiling", "unsolved goals"]),
        ("axioms", "tests/lean_negative/Reduce.lean", 1, ["axiom audit failed:", "native_decide", "is a custom axiom"]),
        ("axioms", "tests/lean_negative/NoProof.lean", 1, ["declares no theorems; nothing is proved"]),
        ("axioms", "tests/adversarial/bridge/fixtures/SkipKernel.lean", 1, ["kernel rejected the module", "skFalse"]),
        ("defs", "tests/adversarial/bridge/fixtures/ImplBy.lean", 1, ["clampCore is marked @[implemented_by fastClamp]"]),
        ("axioms", "tests/adversarial/bridge/fixtures/PrivateNative.lean", 1, ["_private.RavenAudited.0.hidden_fact", "is a custom axiom"]),
        ("defs", "tests/adversarial/bridge/fixtures/InternalNs.lean", 1, ["_trusted.trustMe is a custom axiom"]),
        ("axioms", "tests/adversarial/bridge/fixtures/ShadowNs.lean", 1, ["shFact depends on"]),
        ("axioms", "tests/adversarial/bridge/fixtures/SpoofCount.lean", 1, ["declares no theorems; nothing is proved"]),
    ]
    for mode, fixture, status, needles in cases:
        code, out, err = run([PY, script, mode, fixture], env=env)
        text = out + err
        check(f"audit --lean: {mode} {fixture} -> exit {status}", code == status and all(n in text for n in needles) and ("audit ok" in out) == (status == 0), (code, text))


# ------------------------------------------------------------------- codegen
INT, STR, BOOL = {"kind": "int"}, {"kind": "str"}, {"kind": "bool"}


def q_row(fields, other=None):
    return {"kind": "row", "fields": [{"fieldName": n, "fieldType": t} for n, t in fields], "other": other or {"kind": "empty"}}


def q_rec(*fields, other=None):
    return {"kind": "rec", "fields": q_row(fields, other)}


def q_tup(*types_):
    return {"kind": "tup", "fields": q_row([(str(i), t) for i, t in enumerate(types_)])}


def q_sum(*variants):
    return {"kind": "sum", "fields": q_row(variants)}


def q_const(name):
    return {"kind": "const", "name": name}


def q_var(name, type_):
    return {"kind": "var", "name": name, "typeAnnotation": type_}


def q_typedef(name, type_):
    return {"kind": "typedef", "name": name, "type": type_}


def t_codegen(tmp: Path) -> None:
    cg = load("port_codegen", ROOT / "quint-odin/codegen.py")
    work = tmp / "codegen"
    (work / "model").mkdir(parents=True)
    spec = write(work / "model/spec.qnt", "module m { var count: int }\n")
    act = q_typedef("Act", q_sum(("Inc", q_tup()), ("Put", q_rec(("k", STR), ("v", INT))), ("Set", INT)))
    base_decls = [act, q_var("last", q_const("Act")), q_var("count", INT), q_var("items", {"kind": "set", "elem": INT}),
                  q_var("pairs", {"kind": "fun", "arg": STR, "res": q_tup(INT, BOOL)})]
    base_manifest = {"spec": "model/spec.qnt", "package": "main", "prefix": "m", "action": {"var": "last"}}
    real_typecheck = cg.typecheck

    def gen(decls, manifest=None, modules=None, entry=None):
        m = dict(base_manifest) if manifest is None else manifest
        path = write(work / "model/raven.model.json", json.dumps(m))
        ir = {"modules": modules if modules is not None else [{"name": "m", "declarations": decls}]}
        cg.typecheck = lambda _spec: ir
        try:
            with cwd(work):
                if entry:
                    return call(cg.main, [entry, "model/raven.model.json"])
                box = {}

                def produce():
                    box["files"] = cg.generate("model/raven.model.json")

                status, out, err = call(produce)
                return status, box.get("files"), err
        finally:
            cg.typecheck = real_typecheck

    status, files, err = gen(base_decls)
    check("codegen: supported schema generates two files", status == 0 and files is not None and [p for p, _ in files] == ["model/m_types.gen.odin", "model/m_adapter.gen.odin"], (status, err))
    if files:
        types_text, adapter = files[0][1], files[1][1]
        fingerprint = sha(spec.read_bytes() + b"\0" + (work / "model/raven.model.json").read_bytes())
        header = f"// Code generated by raven-quint codegen from model/spec.qnt (module m). DO NOT EDIT.\n// raven-codegen-fingerprint: {fingerprint}\npackage main\n\n"
        check("codegen: header carries the spec+manifest fingerprint", types_text.startswith(header) and adapter.startswith(header), types_text[:300])
        for needle in ["Act :: union {\n    Act_Inc,\n    Act_Put,\n    Act_Set,\n}", "Act_Inc :: struct {}", "Act_Put :: struct {\n    k: string,\n    v: i64,\n}",
                       "Act_Set :: struct {\n    value: i64,\n}", "Tuple_1 :: struct {\n    f0: i64,\n    f1: bool,\n}",  # decode_set_0 took counter 0
                       "Expected :: struct {\n    count: i64,\n    items: []i64,\n    pairs: []q.Entry(string, Tuple_1),\n}", "Action :: Act\n", 'import q "../quint-odin"\n']:
            check(f"codegen types: {needle.splitlines()[0]!r}", needle in types_text, types_text)
        check("codegen types: declarations sorted, Expected and Action last",
              0 < types_text.find("Act ::") < types_text.find("Act_Inc ::") < types_text.find("Act_Put ::") < types_text.find("Act_Set ::")
              < types_text.find("Tuple_1 ::") < types_text.find("Expected ::") < types_text.find("Action ::"), types_text)
        for needle in ['    q.require_exact_fields(row, {"last", "count", "items", "pairs"}) or_return\n',
                       '    if e := q.require_exact_fields(row, {"last", "count", "items", "pairs"}); e != nil { return {}, e }\n    return decode_Act(q.field_value(row, "last"), a)\n}\n',
                       '    idx, payload, err := q.decode_variant(v, {"Inc", "Put", "Set"})\n',
                       '    q.require_exact_fields(rec, {"k", "v"}) or_return\n', "    t := q.expect_tuple(v, 2) or_return\n",
                       "decode_i64 :: proc(v: q.Value, a: mem.Allocator) -> (i64, q.Decode_Error) {\n    return q.expect_int(v, i64)\n}",
                       '        if e := q.expect_unit(payload); e != nil { return nil, q.in_field(e, "Inc") }\n',
                       '    return nil, q.Decode_Fault{.Type_Mismatch, "unreachable variant index", 0}\n']:
            check(f"codegen adapter: {needle.strip().splitlines()[0][:60]!r}", needle in adapter, adapter)
        check("codegen: deterministic", gen(base_decls)[1] == files)
    status, files2, err = gen(base_decls, dict(base_manifest, int_types={"Expected.count": "u8", "Act_Put.v": "i32", "default": "i16"}))
    check("codegen: int_types select widths by path", status == 0 and files2 and "    count: u8,\n    items: []i16,\n" in files2[0][1] and "    v: i32,\n" in files2[0][1], (status, err))
    status, files3, err = gen([q_var("op", STR), q_var("amount", INT), q_var("total", INT)], dict(base_manifest, action={"vars": ["op", "amount"]}))
    check("codegen: flat action variables", status == 0 and files3 and "Action :: struct {\n    op: string,\n    amount: i64,\n}" in files3[0][1]
          and "Expected :: struct {\n    total: i64,\n}" in files3[0][1] and "import q " not in files3[0][1], (status, err))

    def with_var(type_, *typedefs):
        return [act, *typedefs, q_var("last", q_const("Act")), q_var("x", type_)]

    refusals = [
        ("Odin keyword as a variable", [act, q_var("last", q_const("Act")), q_var("proc", INT)], None, '"proc" is an Odin keyword'),
        ("invalid identifier as a variable", [act, q_var("last", q_const("Act")), q_var("a-b", INT)], None, '"a-b" is not a valid Odin identifier'),
        ("identifier with a trailing newline", [act, q_var("last", q_const("Act")), q_var("ab\n", INT)], None, "is not a valid Odin identifier"),
        ("keyword as a record field", with_var(q_const("R"), q_typedef("R", q_rec(("defer", INT)))), None, '"defer" is an Odin keyword'),
        ("keyword as a sum variant", [q_typedef("Act", q_sum(("nil", q_tup()))), q_var("last", q_const("Act")), q_var("x", INT)], None, '"nil" is an Odin keyword'),
        ("user type named Rec_0", with_var(q_const("Rec_0"), q_typedef("Rec_0", q_rec(("a", INT)))), None, 'type name "Rec_0" is reserved for generated types'),
        ("user type named Tuple_12", with_var(q_const("Tuple_12"), q_typedef("Tuple_12", INT)), None, 'type name "Tuple_12" is reserved for generated types'),
        ("Action collision with vars", with_var(q_const("Action"), q_typedef("Action", q_rec(("a", INT)))),
         dict(base_manifest, action={"vars": ["last"]}), 'type name "Action" collides'),
        ("user type named Expected", with_var(q_const("Expected"), q_typedef("Expected", q_rec(("a", INT)))), None, 'type name "Expected" is reserved for generated types'),
        ("recursive type", with_var(q_const("L"), q_typedef("L", q_rec(("next", q_const("L"))))), None, "recursive type L is unsupported"),
        ("polymorphic type variable", with_var({"kind": "var", "name": "a"}), None, "polymorphic type variable 'a' is unsupported"),
        ("open record row", with_var(q_rec(("a", INT), other={"kind": "var", "name": "r"})), None, "open (polymorphic) record rows are unsupported"),
        ("malformed row", with_var({"kind": "rec", "fields": {"kind": "list"}}), None, "unexpected row shape"),
        ("unknown type", with_var(q_const("Nope")), None, "unknown type Nope"),
        ("operator type", with_var({"kind": "oper"}), None, "operator types cannot appear in state or actions"),
        ("anonymous sum", with_var(q_sum(("A", q_tup()))), None, "anonymous sum types are unsupported"),
        ("unknown type kind", with_var({"kind": "real"}), None, "unsupported Quint type kind 'real'"),
        ("variant type colliding with a user type", with_var(q_const("Act_Inc"), q_typedef("Act_Inc", q_rec(("a", INT)))), None, 'generated type name "Act_Inc" is declared twice'),
        ("int_types key matching nothing", base_decls, dict(base_manifest, int_types={"Expected.cuont": "i32"}), 'int_types key "Expected.cuont" matches no integer field'),
        ("unsupported integer width", base_decls, dict(base_manifest, int_types={"Expected.count": "i7"}), "int_types[Expected.count] = i7 is not a supported Odin integer type"),
        ("unsupported default width", base_decls, dict(base_manifest, int_types={"default": "f64"}), "is not a supported Odin integer type"),
        ("action variable not declared", base_decls, dict(base_manifest, action={"var": "nope"}), "action var nope is not declared"),
        ("action variable without a named sum type", base_decls, dict(base_manifest, action={"var": "count"}), "action var count must have a named sum type"),
        ("flat action variable not declared", base_decls, dict(base_manifest, action={"vars": ["count", "nope"]}), "action var nope is not declared"),
        ("no state variable left", [act, q_var("last", q_const("Act"))], None, "no state variables remain after removing the action variables"),
        ("manifest without action", base_decls, {k: v for k, v in base_manifest.items() if k != "action"}, 'manifest "action" must be'),
        ("manifest without prefix", base_decls, {k: v for k, v in base_manifest.items() if k != "prefix"}, 'lacks "prefix"'),
        ("manifest without package", base_decls, dict(base_manifest, package=""), 'lacks "package"'),
        ("module without variables", [act], None, "declares no variables"),
    ]
    for name, decls, manifest, needle in refusals:
        status, files, err = gen(decls, manifest)
        check(f"codegen: {name} fails closed", status == 1 and files is None and needle in err, (status, err))
    two = [{"name": "a", "declarations": base_decls}, {"name": "b", "declarations": base_decls}]
    check("codegen: ambiguous module fails closed", gen(None, None, two)[0] == 1 and gen(None, dict(base_manifest, module="zz"), two)[0] == 1)
    check("codegen: named module is selected", gen(None, dict(base_manifest, module="b"), two)[0] == 0)

    status, out, err = gen(base_decls, entry="generate")
    check("codegen generate: writes both files", status == 0 and out == "wrote model/m_types.gen.odin\nwrote model/m_adapter.gen.odin\n", (status, out, err))
    status, out, err = gen(base_decls, entry="check")
    check("codegen check: fresh files are up to date", (status, out) == (0, "codegen: 2 files up to date\n"), (status, out, err))
    adapter_file = work / "model/m_adapter.gen.odin"
    adapter_file.write_bytes(adapter_file.read_bytes().replace(b"or_return", b"or_return ", 1))
    status, out, err = gen(base_decls, entry="check")
    check("codegen check: an edited file fails", status == 1 and "model/m_adapter.gen.odin is stale or edited" in err and "up to date" not in out, (status, out, err))
    gen(base_decls, entry="generate")
    status, out, err = gen(base_decls + [q_var("extra", INT)], entry="check")
    check("codegen check: a schema change makes both files stale", status == 1 and err.count("is stale or edited") == 2, (status, err))
    status, out, err = gen(base_decls, dict(base_manifest, int_types={"default": "i32"}), entry="check")
    check("codegen check: a manifest change makes both files stale", status == 1 and err.count("is stale or edited") == 2, (status, err))
    adapter_file.unlink()
    status, out, err = gen(base_decls, entry="check")
    check("codegen check: a missing file fails", status == 1 and "codegen: missing model/m_adapter.gen.odin" in err, (status, err))
    with cwd(work):
        check("codegen: usage and missing manifest fail", call(cg.main, [])[0] == 1 and call(cg.main, ["bogus", "model/raven.model.json"])[0] == 1
              and call(cg.main, ["check", "model/absent.json"])[0] == 1)

    # typecheck itself: a failing or erroring quint must stop generation.
    def quint_stub(status, ir_text):
        def fake_run(argv, **_kwargs):
            if ir_text is not None:
                Path(argv[argv.index("--out") + 1]).write_text(ir_text, encoding="utf-8")
            return types.SimpleNamespace(returncode=status, stdout="", stderr="")
        return types.SimpleNamespace(run=fake_run)

    real_subprocess = cg.subprocess
    with cwd(work):
        try:
            cg.subprocess = quint_stub(1, '{"modules":[]}')
            status, _, err = call(cg.typecheck, "model/spec.qnt")
            check("codegen typecheck: quint failure fails closed", status == 1 and "quint typecheck model/spec.qnt failed (status 1)" in err, (status, err))
            cg.subprocess = quint_stub(0, '{"modules":[],"errors":[{"explanation":"bad"}]}')
            status, _, err = call(cg.typecheck, "model/spec.qnt")
            check("codegen typecheck: reported errors fail closed", status == 1 and 'typecheck errors in model/spec.qnt: [{"explanation":"bad"}]' in err, (status, err))
            cg.subprocess = quint_stub(0, '{"modules":[{"name":"m"}],"errors":[]}')
            box = {}
            status, _, err = call(lambda: box.update(ir=cg.typecheck("model/spec.qnt")))
            check("codegen typecheck: clean IR is returned", status == 0 and box.get("ir") == {"modules": [{"name": "m"}], "errors": []}, (status, err))
        finally:
            cg.subprocess = real_subprocess


def t_codegen_quint() -> None:
    for manifest in ["examples/counter_declarative/raven.model.json", "examples/gate_controller/replay/raven.model.json",
                     "examples/kv_lease/raven.model.json", "examples/rate_limiter/raven.model.json"]:
        code, out, err = run([PY, ROOT / "quint-odin/codegen.py", "check", manifest])
        check(f"codegen --quint: {manifest} is up to date (files generated by codegen.mjs)", (code, out) == (0, "codegen: 2 files up to date\n"), (code, out, err))


# -------------------------------------------------------------------- shrink
SHRINK_TRACE = ('{ "#meta": {"a": 12345678901234567890123, "f": 5.0},\n "vars": ["i"], "states": [ {"i":0,"big":99999999999999999999, "d":1,"d":2} ,'
                ' {"i":1,"x":5.0},{"i":2,"s":"}],\\"é"},{"i":3} ], "loop": 2 }\n')
SHRINK_HEAD = '{"#meta": {"a": 12345678901234567890123, "f": 5.0},"vars": ["i"],"states": [{"i":0,"big":99999999999999999999, "d":1,"d":2}'


def t_shrink(tmp: Path) -> None:
    sh = load("port_shrink", ROOT / "quint-odin/shrink.py")
    work = tmp / "shrink"
    work.mkdir()
    real_subprocess = sh.subprocess
    calls = []

    def go(trace: str, behaviour, existing_output: bool = False, argv_extra=()):
        """behaviour(n_states, call_index, case_file) -> (status, stderr)."""
        calls.clear()

        def fake_run(argv, **_kwargs):
            text = Path(argv[1]).read_text(encoding="utf-8")
            status, stderr = behaviour(text.count('"i":'), len(calls), argv[1])
            calls.append((argv[0], text))
            return types.SimpleNamespace(returncode=status, stdout="", stderr=stderr)

        write(work / "in.json", trace)
        out = work / "out.json"
        out.unlink(missing_ok=True)
        if existing_output:
            out.write_text("keep")
        sh.subprocess = types.SimpleNamespace(run=fake_run)
        try:
            with cwd(work):
                status, stdout, _ = call(sh.main, ["in.json", "out.json", "--runner", "fake-runner", *argv_extra])
        finally:
            sh.subprocess = real_subprocess
        leftovers = [p.name for p in (work / ".raven").glob("shrink.*")] if (work / ".raven").exists() else []
        return status, stdout, (out.read_text(encoding="utf-8") if out.exists() else None), leftovers

    def fails_from(k: int, kind: str = " kind STATE", action: str = "Step"):
        return lambda n, _i, case: (1, f"noise\n{case} step {k} action {action}{kind}\nmore\n") if n > k else (0, "")

    status, stdout, produced, leftovers = go(SHRINK_TRACE, fails_from(1))
    check("shrink: minimal failing prefix, original bytes kept, loop beyond the prefix dropped",
          (status, stdout, produced) == (0, "First failing step 1\nFailure: action Step kind STATE\n", SHRINK_HEAD + ',{"i":1,"x":5.0}]}\n'), (status, stdout, produced))
    check("shrink: every prefix is probed twice with the chosen runner", len(calls) % 2 == 0 and all(a[1] == b[1] for a, b in zip(calls[0::2], calls[1::2])) and {c[0] for c in calls} == {"fake-runner"})
    check("shrink: scratch directory removed", leftovers == [])
    status, stdout, produced, _ = go(SHRINK_TRACE, fails_from(3, kind=""))
    check("shrink: full-length prefix keeps loop; legacy diagnostic",
          (status, stdout, produced) == (0, "First failing step 3\nFailure: action Step kind LEGACY\n",
                                         SHRINK_HEAD + ',{"i":1,"x":5.0},{"i":2,"s":"}],\\"é"},{"i":3}],"loop": 2}\n'), (status, stdout, produced))
    status, stdout, produced, _ = go(SHRINK_TRACE, fails_from(0))
    check("shrink: failure in the first state", (status, produced) == (0, SHRINK_HEAD + "]}\n"), (status, produced))

    refusals = [
        ("passing trace", SHRINK_TRACE, lambda n, i, case: (0, ""), "Trace passes replay"),
        ("nondeterministic diagnostic", SHRINK_TRACE, lambda n, i, case: (1, f"{case} step 1 action A{i % 2} kind STATE\n"), "Nondeterministic failure at prefix 4"),
        ("nondeterministic verdict", SHRINK_TRACE, lambda n, i, case: (i % 2, f"{case} step 3 action A kind STATE\n"), "Nondeterministic failure at prefix 4"),
        ("malformed trace (PARSE)", SHRINK_TRACE, fails_from(0, kind=" kind PARSE"), "Refusing to shrink: the trace is malformed"),
        ("malformed trace (BAD_TRACE)", SHRINK_TRACE, fails_from(0, kind=" kind BAD_TRACE"), "Refusing to shrink: the trace is malformed"),
        ("runner crash (status 2)", SHRINK_TRACE, lambda n, i, case: (2, f"{case} step 1 action A kind STATE\n"), "Runner crashed or failed without a step diagnostic (status 2)"),
        ("runner killed by a signal", SHRINK_TRACE, lambda n, i, case: (-9, ""), "Runner crashed or failed without a step diagnostic (status null)"),
        ("failure without a diagnostic", SHRINK_TRACE, lambda n, i, case: (1, "boom\n"), "Runner crashed or failed without a step diagnostic (status 1)"),
        ("diagnostic for another file", SHRINK_TRACE, lambda n, i, case: (1, "other.json step 1 action A kind STATE\n"), "Runner crashed or failed without a step diagnostic"),
        ("unparseable diagnostic", SHRINK_TRACE, lambda n, i, case: (1, f"{case} step x action A\n"), "Unparseable step diagnostic"),
        ("minimal prefix failing elsewhere", SHRINK_TRACE, lambda n, i, case: (1, f"{case} step {n} action A kind STATE\n"), "does not fail at its last state"),
        ("minimal prefix failing differently", SHRINK_TRACE, lambda n, i, case: (1, f"{case} step {n - 1} action A kind {'STATE' if n == 4 else 'REJECT'}\n"), "Minimal prefix fails differently from the input"),
        ("duplicate top-level key", SHRINK_TRACE.replace('"vars"', '"states"'), fails_from(1), 'duplicate top-level key "states"'),
        ("duplicate top-level key via an escape", SHRINK_TRACE.replace('"vars"', '"\\u0073tates"'), fails_from(1), 'duplicate top-level key "states"'),
        ("trailing data", SHRINK_TRACE + "{}", fails_from(1), "trailing data after the trace"),
        ("states is not an array", '{"states": {"i":0}}', fails_from(0), "Missing states"),
        ("no states member", '{"vars": ["i"]}', fails_from(0), "Missing states"),
        ("empty states", '{"states": []}', fails_from(0), "Missing states"),
        ("not an object", '[{"i":0}]', fails_from(0), "trace is not a JSON object"),
        ("unterminated string", '{"states": [{"i":0,"s":"abc}]}', fails_from(0), "unterminated string"),
        ("missing colon", '{"states" [{"i":0}]}', fails_from(0), 'expected ":"'),
        ("unterminated array", '{"states": [{"i":0}', fails_from(0), "unexpected character"),
        ("nesting too deep", '{"states": [' + "[" * 300 + "]" * 300 + "]}", fails_from(0), "nesting too deep"),
    ]
    for name, trace, behaviour, needle in refusals:
        status, stdout, produced, leftovers = go(trace, behaviour)
        check(f"shrink: {name} is refused, nothing written", needle in str(status) and produced is None and stdout == "" and leftovers == [], (status, stdout, produced, leftovers))
    status, stdout, produced, leftovers = go(SHRINK_TRACE, fails_from(1), existing_output=True)
    check("shrink: an existing NEW_FILE is never overwritten", str(status).startswith("FileExistsError") and produced == "keep" and leftovers == [], (status, produced))
    with cwd(work):
        check("shrink: usage -> exit 2", call(sh.main, ["in.json"])[0] == 2 and call(sh.main, ["a", "b", "c"])[0] == 2 and call(sh.main, ["a", "b", "--runner"])[0] == 2)
    code, out, err = run([PY, ROOT / "quint-odin/shrink.py", "absent.json", "out.json"], cwd=work)
    check("shrink: command line errors exit 1 with a message", code == 1 and err.startswith("Error: ") and out == "", (code, out, err))


def main(argv: list[str]) -> int:
    unknown = [a for a in argv if a not in ("--lean", "--quint")]
    if unknown:
        print("usage: port_regression.py [--lean] [--quint]", file=sys.stderr)
        return 2
    (ROOT / ".raven").mkdir(exist_ok=True)
    tmp = Path(tempfile.mkdtemp(prefix="port_regression.", dir=ROOT / ".raven"))
    try:
        t_static()
        t_diff(tmp)
        t_q2l()
        t_replace_once(tmp)
        t_tamper_kv(tmp)
        t_tools(tmp)
        t_rl_mutate(tmp)
        t_lean_error_theorems(tmp)
        t_bindings(tmp)
        t_audit_static(tmp)
        t_codegen(tmp)
        t_shrink(tmp)
        if "--lean" in argv:
            t_audit_lean()
        if "--quint" in argv:
            t_codegen_quint()
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    skipped = [flag for flag in ("--lean", "--quint") if flag not in argv]
    print(f"port_regression: {passed} passed, {len(failed)} failed" + (f" (not run: {' '.join(skipped)})" if skipped else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
