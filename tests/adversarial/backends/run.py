"""Adversarial audit of the advanced Quint and Lean emitters: independent three-way comparison.

Run as:  mise exec -- python3 -I tests/adversarial/backends/run.py [--only CASE ...] [--skip-quint] [--skip-lean]

Unlike tests/parity_corpus/run_parity.py, the IR evaluator is NOT an oracle here. For every case in
tests/adversarial/backends/cases/NAME (an Odin package NAME.odin plus calls.json):

  Native  a driver generated from calls.json imports the real package and is built by the real Odin compiler; each
          call runs in its own process and prints the final value of the leading `^T` argument, the result and every
          other mutable argument with Odin's own formatter;
  Quint   the extraction is loaded by the real `quint` REPL and each call expression is evaluated there;
  Lean    the extraction is compiled by real Lean and each call is `#eval`uated.

The three printed values are parsed into trees and compared. Rules:
  * native value: both backends must return the same value and no fault;
  * native bounds traps must have a diagnostic and both backends must match its kind;
  * a call marked "model": "<Fault>" (faults that exist only in the model: Overflow, Bound_Exceeded, Measure_*):
    both backends must report exactly that fault; native is not compared;
  * "quint_fault" overrides only the bounded Quint expectation. Lean must still match native execution.
  * "zero_probe" calls must trap like the independent arithmetic control unless an earlier operand trips a bounds check.
A divergence is a silently wrong accepted program. A case may also state "refuse": {"quint": CODE, "lean": CODE}
(the extraction must fail closed with that diagnostic and write no file).

calls.json:
  { "quint_flags": [...], "lean_flags": [...], "refuse": {...},
    "calls": [ { "proc": NAME, "odin": NATIVE_NAME?, "void": bool?, "model": FAULT?, "args": [ARG, ...] } ],
    "quint_fields": { ODIN_FIELD: QUINT_FIELD }, "quint_names": { PROC: EMITTED_PROC },
    "mutants": [ { "name": ..., "find": ..., "replace": ..., "kills": ["quint","lean"]? } ] }
  ARG: int | bool | [ARG...] (fixed array) | {field: ARG} (struct)
     | {"$":"ptr","t":ODIN_TYPE,"v":ARG}            mutable `^T` argument (leading struct pointer = state)
     | {"$":"slice","t":ODIN_ELEM_TYPE,"v":[...],"mut":bool}
     | {"$":"enum","t":TYPE,"v":MEMBER}
     | {"$":"any","of":[ARG...]}                    cartesian product over the alternatives
  Odin types of the package are written with the `p.` prefix (p.Table).

Seeded source mutants must cause a result mismatch in each selected backend.
Each run writes its own .raven/adversarial_backends/run.*/log.txt.
"""

import argparse
import functools
import itertools
import json
import os
import pathlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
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

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
try:
    from fault_controls import Anchor, gate
finally:
    del sys.path[0]

_lean_path_spec = _scratch_import.spec_from_file_location("raven_lean_path", ROOT / "tests" / "_lean_path.py")
_lean_path = _scratch_import.module_from_spec(_lean_path_spec)
_lean_path_bytecode = sys.dont_write_bytecode
try:
    sys.dont_write_bytecode = True
    _lean_path_spec.loader.exec_module(_lean_path)
finally:
    sys.dont_write_bytecode = _lean_path_bytecode

HERE = pathlib.Path(__file__).resolve().parent
CASES = HERE / "cases"
PARENT = ROOT / ".raven" / "adversarial_backends"
PARENT.mkdir(parents=True, exist_ok=True)
OUT = (_scratch := Scratch(PARENT, "run.")).path.resolve(strict=True)
LOG = OUT / "log.txt"
IR = OUT / "raven-ir"
SPEC_ROOT = ROOT / "tests" / "parity_native"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
ADV = "--fragment=advanced"

ap = argparse.ArgumentParser()
ap.add_argument("--only", nargs="*", default=[])
ap.add_argument("--skip-quint", action="store_true")
ap.add_argument("--skip-lean", action="store_true")
ARGS = ap.parse_args()
BACKENDS = [b for b in ("quint", "lean") if not getattr(ARGS, "skip_" + b)]

OUT.mkdir(parents=True, exist_ok=True)
LOG.write_text("")


def build_env() -> dict:
    env = dict(os.environ)
    env.update(json.loads(subprocess.run(["mise", "env", "--json"], capture_output=True, text=True, cwd=ROOT, check=True).stdout))
    lean = subprocess.run(["mise", "where", "github:leanprover/lean4"], capture_output=True, text=True, cwd=ROOT, check=True).stdout.strip()
    _lean_path.pin_lean_path(env, lean, ROOT)
    env.pop("LEAN_PATH", None)
    return env


ENV = build_env()


def log(text: str) -> None:
    with LOG.open("a") as f:
        f.write(text + "\n")


def say(text: str) -> None:
    print(text, flush=True)
    log(text)


def run(args, timeout=600, stdin=None, quiet=False) -> subprocess.CompletedProcess:
    args = [str(a) for a in args]
    try:
        r = subprocess.run(args, capture_output=True, text=True, cwd=ROOT, env=ENV, timeout=timeout, input=stdin)
    except subprocess.TimeoutExpired:
        if not quiet:
            log("$ " + " ".join(args) + "\n  TIMEOUT")
        return subprocess.CompletedProcess(args, -999, "", "timeout")
    if not quiet:
        log("$ " + " ".join(args) + f"\n  exit {r.returncode}")
        if r.returncode != 0:
            log((r.stdout + r.stderr)[-4000:])
    return r


# ---------------------------------------------------------------------------------------------------------------
# value trees: int | bool | ("enum", name) | ("str", s) | list | dict | ("tuple", [..]) | ("ok", v) | ("err", name)
# ---------------------------------------------------------------------------------------------------------------

TOKEN = re.compile(r"\s*(#v\[|#\[|:=|-?\d+|\"[^\"]*\"|[A-Za-z_«][A-Za-z_0-9.»]*|[{}\[\](),:=])")


class Parser:
    def __init__(self, text: str):
        self.toks = []
        pos = 0
        text = text.strip()
        while pos < len(text):
            m = TOKEN.match(text, pos)
            if not m:
                raise ValueError(f"cannot tokenize at {text[pos:pos + 40]!r}")
            self.toks.append(m.group(1))
            pos = m.end()
        self.i = 0

    def peek(self):
        return self.toks[self.i] if self.i < len(self.toks) else None

    def take(self, want=None):
        t = self.peek()
        if t is None or (want is not None and t != want):
            raise ValueError(f"expected {want!r}, got {t!r}")
        self.i += 1
        return t

    def seq(self, close):
        items = []
        while self.peek() != close:
            items.append(self.value())
            if self.peek() == ",":
                self.take()
        self.take(close)
        return items

    def value(self):
        t = self.take()
        if t in ("#v[", "#[", "["):
            return self.seq("]")
        if t == "(":
            items = self.seq(")")
            return items[0] if len(items) == 1 else ("tuple", items)
        if t == "{":
            return self.fields()
        if re.fullmatch(r"-?\d+", t):
            return int(t)
        if t == "true":
            return True
        if t == "false":
            return False
        if t.startswith('"'):
            return ("str", t[1:-1])
        if t == "Except.ok":
            return ("ok", self.value())
        if t == "Except.error":
            v = self.value()
            return ("err", v[1].split(".")[-1])
        if self.peek() == "{":  # Odin: Name{f = v}
            self.take()
            return self.fields()
        return ("enum", t)

    def fields(self):
        d = {}
        while self.peek() != "}":
            name = self.take().strip("«»")
            if name in d or self.take() not in ("=", ":=", ":"):
                raise ValueError(f"duplicate or malformed field {name}")
            d[name] = self.value()
            if self.peek() == ",":
                self.take()
        self.take("}")
        return d


def parse(text: str):
    # Odin prints instantiated records as Stack($T=i8, $N=2){...}.
    text = re.sub(r"(?<=[a-zA-Z0-9_])\(\$\w+=\w+(?:,\s*\$\w+=\w+)*\)(?=\{)", "", text)
    p = Parser(text)
    v = p.value()
    if p.peek() is not None:
        raise ValueError(f"trailing {p.peek()!r}")
    return v


def norm_field(name: str) -> str:
    return next((src for src, dst in QUINT_FIELDS.items() if name == dst), name)


def same(a, b) -> bool:
    """a: native tree, b: backend tree"""
    if isinstance(a, bool) or isinstance(b, bool):
        return isinstance(a, bool) and isinstance(b, bool) and a == b
    if isinstance(a, int) or isinstance(b, int):
        return isinstance(a, int) and isinstance(b, int) and a == b
    if isinstance(a, list) or isinstance(b, list):
        return isinstance(a, list) and isinstance(b, list) and len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
    if isinstance(a, dict) or isinstance(b, dict):
        if not (isinstance(a, dict) and isinstance(b, dict)):
            return False
        an = {norm_field(k): v for k, v in a.items()}
        bn = {norm_field(k): v for k, v in b.items()}
        return len(a) == len(an) == len(b) == len(bn) and an.keys() == bn.keys() and all(same(an[k], bn[k]) for k in an)
    if a[0] in ("enum", "str") and b[0] in ("enum", "str"):
        x, y = a[1].split(".")[-1], b[1].split(".")[-1]
        return x == y or y.endswith("_" + x) or x.endswith("_" + y)
    return a == b


# ---------------------------------------------------------------------------------------------------------------
# call expansion and rendering
# ---------------------------------------------------------------------------------------------------------------

def expand(arg):
    """all concrete alternatives of an ARG"""
    if isinstance(arg, list):
        return [list(c) for c in itertools.product(*[expand(x) for x in arg])]
    if isinstance(arg, dict):
        if arg.get("$") == "any":
            return [alt for x in arg["of"] for alt in expand(x)]
        if arg.get("$") in ("ptr", "slice"):
            return [{**arg, "v": v} for v in expand(arg["v"])]
        if arg.get("$") == "enum":
            return [arg]
        keys = list(arg)
        return [dict(zip(keys, c)) for c in itertools.product(*[expand(arg[k]) for k in keys])]
    return [arg]


QUINT_FIELDS: dict = {}


def lit(arg, lang: str) -> str:
    if isinstance(arg, bool):
        return "true" if arg else "false"
    if isinstance(arg, int):
        return str(arg) if arg >= 0 or lang == "odin" else f"({arg})"
    if isinstance(arg, list):
        inner = ", ".join(lit(x, lang) for x in arg)
        return {"odin": "{%s}", "quint": "[%s]", "lean": "#v[%s]"}[lang] % inner
    tag = arg.get("$")
    if tag == "ptr":
        return lit(arg["v"], lang)
    if tag == "slice":
        inner = ", ".join(lit(x, lang) for x in arg["v"])
        return {"odin": "{%s}", "quint": "[%s]", "lean": "#[%s]"}[lang] % inner
    if tag == "enum":
        return {"odin": "." + arg["v"], "quint": f"{arg['t']}_{arg['v']}", "lean": "." + arg["v"]}[lang]
    if lang == "odin":
        return "{" + ", ".join(f"{k} = {lit(v, lang)}" for k, v in arg.items()) + "}"
    if lang == "quint":
        return "{ " + ", ".join(f"{QUINT_FIELDS.get(k, k)}: {lit(v, lang)}" for k, v in arg.items()) + " }"
    return "{ " + ", ".join(f"{k} := {lit(v, lang)}" for k, v in arg.items()) + " }"


def tagged(arg, tag) -> bool:
    return isinstance(arg, dict) and arg.get("$") == tag


def output_names(args: list) -> dict[int, str]:
    # Only a leading pointer to a record is the state. Mutable parameter
    # indices count ordinary parameters, excluding the separate state.
    outputs = {}
    if args and tagged(args[0], "ptr"):
        first = args[0]["v"]
        if isinstance(first, dict) and "$" not in first:
            outputs[0] = "st"
    offset = len(outputs)
    for i, a in enumerate(args[offset:], offset):
        if tagged(a, "ptr") or (tagged(a, "slice") and a.get("mut")):
            outputs[i] = f"o{i - offset}"
    return outputs


def components(call) -> list:
    """Lean returns state, result and updated arguments in that order."""
    names = list(output_names(call["args"]).values())
    if not call.get("void"):
        names.insert(1 if "st" in names else 0, "ret")
    return names


def odin_driver(case: str, calls: list) -> str:
    out = ["package main", "", 'import "core:fmt"', 'import "core:os"', f'import p "adv:{case}"', ""]
    for n, c in enumerate(calls):
        out.append(f"call_{n} :: proc() {{")
        actual = []
        printed = {}
        outputs = output_names(c["args"])
        for i, a in enumerate(c["args"]):
            if tagged(a, "ptr"):
                out.append(f"    a{i}: {a['t']} = {lit(a, 'odin')}")
                actual.append(f"&a{i}")
                printed[outputs[i]] = f"a{i}"
            elif tagged(a, "slice"):
                out.append(f"    a{i} := []{a['t']}{lit(a, 'odin')}")
                actual.append(f"a{i}")
                if a.get("mut"):
                    printed[outputs[i]] = f"a{i}"
            else:
                actual.append(lit(a, "odin"))
        name = c.get("odin", c["proc"])
        invoke = f"p.{name}({', '.join(actual)})"
        if c.get("void"):
            out.append(f"    {invoke}")
        else:
            out.append(f"    r := {invoke}")
            printed["ret"] = "r"
        comps = components(c)
        fmt = " ;; ".join("%v" for _ in comps)
        argl = "".join(", " + printed[k] for k in comps)
        out.append(f'    fmt.printf("RES {fmt}\\n"{argl})')
        out.append("}")
        out.append("")
    out.append("main :: proc() {")
    out.append("    switch os.args[1] {")
    for n in range(len(calls)):
        out.append(f'    case "{n}": call_{n}()')
    out.append("    }")
    out.append("}")
    return "\n".join(out) + "\n"


def lean_namespace(package: str) -> str:
    return "".join(w[:1].upper() + w[1:] for w in package.split("_"))


# ---------------------------------------------------------------------------------------------------------------
# oracles. An outcome is ("val", {comp: tree}) | ("fault", kind) | ("error", text)
# ---------------------------------------------------------------------------------------------------------------

@functools.cache
def zero_signal(op: str):
    exe = OUT / f"probe_{op}"
    result = run(["odin", "build", HERE / "arithmetic_probe.odin", "-file", f"-out:{exe}"])
    if result.returncode:
        raise RuntimeError(result.stderr)
    positive = run([exe, op, "2"])
    if positive.returncode or positive.stdout.strip() != {"div": "2", "rem": "1", "u32_div": "50"}[op]:
        raise RuntimeError(f"bad {op} positive control")
    zero = run([exe, op, "0"])
    if zero.returncode not in {-signal.SIGTRAP, -signal.SIGILL, -signal.SIGFPE} or zero.stdout:
        raise RuntimeError(f"bad {op} zero control: {zero.returncode}")
    return zero.returncode


def native_outcomes(case: str, src: pathlib.Path, calls: list, work: pathlib.Path):
    drv = work / "driver"
    drv.mkdir(parents=True, exist_ok=True)
    (drv / "main.odin").write_text(odin_driver(case, calls))
    exe = work / "driver.bin"
    r = run(["odin", "build", drv, f"-out:{exe}", f"-collection:adv={src.parent}", f"-collection:raven={SPEC_ROOT}", ATTR])
    if r.returncode != 0:
        return None, (r.stdout + r.stderr)[-1500:]
    res = []
    for n, c in enumerate(calls):
        if c.get("model"):
            res.append(("model_only", None))  # the fault exists only in the model; native may wrap or not terminate
            continue
        r = run([exe, str(n)], timeout=20, quiet=True)
        line = next((l for l in r.stdout.splitlines() if l.startswith("RES")), None)
        op = c.get("zero_probe")
        zero = op and c["args"][-1] == 0
        trapped = r.returncode < 0 and r.returncode != -999 and not r.stdout
        if trapped and op not in ("div", "rem") and "Invalid slice indices" in r.stderr:
            res.append(("fault", "Slice_OOB"))
        elif trapped and op not in ("div", "rem") and "out of range" in r.stderr:
            res.append(("fault", "Index_OOB"))
        elif zero:
            if (not trapped or r.returncode != zero_signal(op) or
                    (r.stderr.strip() and not any(msg in r.stderr for msg in ("divide by zero", "Integer divide")))):
                return None, f"unexpected zero-divisor result at {n}: {r.returncode} {r.stdout} {r.stderr}"
            res.append(("fault", "Div_By_Zero"))
        elif r.returncode == 0 and line is not None:
            comps = components(c)
            parts = line[3:].split(" ;; ") if comps else []
            if len(parts) != len(comps):
                return None, f"malformed native output: {line!r}"
            try:
                res.append(("val", {k: parse(t) for k, t in zip(comps, parts)}))
            except ValueError as e:
                res.append(("error", f"unparsable native output {line!r}: {e}"))
        else:
            return None, f"unexpected native exit {r.returncode} at call {n}: {r.stderr[:200]}"
    return res, ""


def extract(backend: str, src: pathlib.Path, out: pathlib.Path, flags: list):
    if out.exists():
        out.unlink()
    r = run([IR, f"extract-{backend}", ADV, *flags, src, "-o", out])
    return r.returncode, r.stdout + r.stderr


def quint_outcomes(module: str, qnt: pathlib.Path, calls: list, names: dict):
    r = run(["quint", "typecheck", qnt])
    if r.returncode != 0:
        return None, "quint typecheck: " + (r.stdout + r.stderr)[-1500:]
    # A tuple lets Quint typecheck unlike return types together. Avoid paying
    # the cost of reloading the full module for every single REPL expression.
    exprs = [f"{names.get(c['proc'], c['proc'])}({', '.join(lit(a, 'quint') for a in c['args'])})" for c in calls]
    batches = [exprs[i:i + 40] for i in range(0, len(exprs), 40)]
    lines = []
    for n, batch in enumerate(batches):
        lines.extend([f'"@@@{n}"', "(" + ", ".join(batch) + ", true)"])
    lines.append('"@@@end"')
    r = run(["quint", "-q", "-r", f"{qnt}::{module}"], stdin="\n".join(lines) + "\n", timeout=1500)
    chunks = re.split(r'^"@@@(\d+|end)"\s*$', r.stdout, flags=re.M)
    if r.returncode or chunks[1::2] != [str(n) for n in range(len(batches))] + ["end"]:
        return None, f"incomplete Quint run (exit {r.returncode}): {(r.stdout + r.stderr)[-500:]}"
    values = []
    for n, batch in enumerate(batches):
        text = chunks[2*n + 2].strip()
        try:
            result = parse(text)
            if not isinstance(result, tuple) or result[0] != "tuple" or len(result[1]) != len(batch) + 1 or result[1][-1] is not True:
                raise ValueError("missing result or tuple sentinel")
            values.extend(result[1][:-1])
        except ValueError as e:
            return None, f"batch {n}: {e}: {text[:300]}"
    res = []
    for c, v in zip(calls, values, strict=True):
        try:
            if v["fault"][0] != "str":
                raise ValueError("missing fault tag")
            fault = v["fault"][1]
            if fault:
                res.append(("fault", fault))
                continue
            comps = {}
            for k in components(c):
                if k in ("st", "ret"):
                    comps[k] = v[k]
                else:
                    key, = [f for f in v if f.startswith(k + "_")]
                    comps[k] = v[key]
            res.append(("val", comps))
        except (ValueError, KeyError, StopIteration, AttributeError, TypeError) as e:
            res.append(("error", f"quint output {str(v)[:300]!r} ({e}) {r.stderr[-300:]}"))
    return res, ""


def lean_outcomes(ns: str, lean: pathlib.Path, calls: list, work: pathlib.Path):
    r = run(["lean", "-DwarningAsError=true", lean])
    if r.returncode != 0:
        return None, "lean: " + (r.stdout + r.stderr)[-1500:]
    text = [lean.read_text(), ""]
    for n, c in enumerate(calls):
        text.append(f'#eval "@@@{n}"')
        args = " ".join("(" + lit(a, "lean") + ")" for a in c["args"])
        text.append(f"open {ns} in\n#eval {ns}.{c['proc']} {args}")
    text.append('#eval "@@@end"')
    f = work / "calls.lean"
    f.write_text("\n".join(text) + "\n")
    r = run(["lean", f], timeout=1500)
    if r.returncode:
        return None, f"Lean exit {r.returncode}: {(r.stdout + r.stderr)[-500:]}"
    chunks = re.split(r'^"@@@(\d+|end)"\s*$', r.stdout, flags=re.M)
    if chunks[1::2] != [str(n) for n in range(len(calls))] + ["end"]:
        return None, "Lean produced incomplete or duplicate result markers"
    got = {chunks[i]: chunks[i + 1] for i in range(1, len(chunks) - 1, 2)}
    res = []
    for n, c in enumerate(calls):
        t = got.get(str(n), "").strip()
        try:
            v = parse(t)
            if v[0] == "err":
                res.append(("fault", v[1]))
                continue
            if v[0] != "ok":
                raise ValueError("not an Except")
            comps = components(c)
            body = v[1]
            if len(comps) == 0:
                parts = []
            elif len(comps) == 1:
                parts = [body]
            else:
                parts = body[1]
                if len(parts) != len(comps):
                    raise ValueError(f"{len(parts)} components, expected {len(comps)}")
            res.append(("val", dict(zip(comps, parts))))
        except (ValueError, KeyError, IndexError, TypeError) as e:
            res.append(("error", f"lean output {t[:300]!r} ({e})"))
    return res, ""


def judge(call, native, backend):
    """'' when `backend` is consistent, else a description."""
    model = call.get("model")
    if backend[0] == "error":
        return backend[1] or "missing backend result"
    if model:
        if backend != ("fault", model):
            return f"expected model fault {model}, got {show(backend)}"
        return ""
    if native[0] == "val":
        if backend[0] != "val":
            return f"native returned {show(native)}, backend faults with {backend[1]}"
        for k, v in native[1].items():
            if not same(v, backend[1][k]):
                return f"component {k}: native {v!r}, backend {backend[1][k]!r}"
        return ""
    if native[0] == "fault":
        return "" if native == backend else f"expected {show(native)}, got {show(backend)}"
    return f"native oracle failed: {native[1]}"


def show(o) -> str:
    return f"{o[0]}:{o[1]!r}"[:400]


# ---------------------------------------------------------------------------------------------------------------
# cases
# ---------------------------------------------------------------------------------------------------------------

def compare(case: str, src: pathlib.Path, spec: dict, calls: list, native, work: pathlib.Path, backends: list):
    """returns {backend: [(proc, description)]}; proc '*' = the backend rejected the package or its own output"""
    found = {b: [] for b in backends}
    outs = {}
    for b in backends:
        ext = {"quint": "qnt", "lean": "lean"}[b]
        gen = work / f"{case}.{ext}"
        status, text = extract(b, src, gen, spec.get(f"{b}_flags", []))
        want = spec.get("refuse", {}).get(b)
        if want:
            if status != 1 or gen.exists() or f"error[{want}]" not in text:
                found[b].append(("*", f"expected refusal {want}, got exit {status}: {text[-300:]}"))
            continue
        if status != 0 or not gen.is_file():
            found[b].append(("*", "extraction refused: " + " | ".join(l for l in text.splitlines() if "error" in l)[:600]))
            continue
        if b == "quint":
            res, err = quint_outcomes(case, gen, calls, spec.get("quint_names", {}))
        else:
            res, err = lean_outcomes(lean_namespace(case), gen, calls, work)
        if res is None:
            found[b].append(("*", "generated file rejected by its own tool: " + err[-700:]))
            continue
        outs[b] = res
    for b, res in outs.items():
        for n, c in enumerate(calls):
            if b == "quint" and "quint_fault" in c:
                if native[n][0] != "val":
                    raise RuntimeError(f"{case}: bounded comparison needs a successful native control")
                why = judge({"model": c["quint_fault"]}, native[n], res[n])
            else:
                why = judge(c, native[n], res[n])
            if why:
                found[b].append((c["proc"], f"{c['proc']}({json.dumps(c['args'])[:200]}): {why}"))
    return found


def run_case(case: str) -> dict:
    cdir = CASES / case
    spec = json.loads((cdir / "calls.json").read_text())
    QUINT_FIELDS.clear()
    QUINT_FIELDS.update(spec.get("quint_fields", {}))
    work = OUT / case
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    calls = []
    for c in spec.get("calls", []):
        for args in itertools.product(*[expand(a) for a in c["args"]]):
            calls.append({**c, "args": list(args)})
    stats = {"calls": len(calls), "unknown": [], "mutants": 0, "problems": []}
    if not calls and any(b not in spec.get("refuse", {}) for b in BACKENDS):
        raise ValueError(f"{case}: empty calls without expected refusal")
    r = run(["odin", "check", cdir, "-no-entry-point", f"-collection:raven={SPEC_ROOT}", ATTR])
    if r.returncode != 0:
        stats["problems"].append(f"{case}: not valid Odin: {(r.stdout + r.stderr)[-600:]}")
        return stats
    native = []
    if calls:
        native, err = native_outcomes(case, cdir, calls, work)
        if native is None:
            stats["problems"].append(f"{case}: native driver does not build: {err}")
            return stats
    kinds = {}
    for o in native:
        kinds[o[0]] = kinds.get(o[0], 0) + 1
    found = compare(case, cdir, spec, calls, native, work, BACKENDS)
    for b, items in found.items():
        stats["unknown"].extend(f"[{case}/{b}] {why}" for _, why in items)
    mutants = spec.get("mutants", [])
    if mutants:
        source = cdir / f"{case}.odin"
        anchors = [Anchor(m["name"], source.name, m["find"]) for m in mutants]
        gate("test:adversarial-backends", len(calls), anchors,
             lambda: check_mutants(case, source.read_text(), spec, calls, native, work, stats),
             root=cdir)
    say(f"case {case}: {len(calls)} calls, native {kinds}, divergences " +
        ", ".join(f"{b}={len(found[b])}" for b in found) + f", mutants killed {stats['mutants']}")
    return stats


def check_mutants(case, text, spec, calls, native, work, stats):
    # Compare the altered extraction against the original native outcomes.
    for m in spec["mutants"]:
        mdir = work / "mutants" / m["name"] / case
        mdir.mkdir(parents=True)
        (mdir / f"{case}.odin").write_text(text.replace(m["find"], m["replace"]))
        mwork = work / "mutants" / m["name"] / "out"
        mwork.mkdir()
        targets = [b for b in m.get("kills", ["quint", "lean"]) if b in BACKENDS]
        if not targets:
            continue
        samples = [(c, v) for c, v in zip(calls, native, strict=True) if not m.get("proc") or c["proc"] == m["proc"]]
        if not samples:
            raise ValueError(f"{case}: no calls exercise mutant {m['name']}")
        mcalls, mnative = zip(*samples)
        mfound = compare(case, mdir, {**spec, "refuse": {}}, mcalls, mnative, mwork, targets)
        for b in targets:
            if "swap_faults" in m:
                first, second = m["swap_faults"]
                mismatch = f": expected fault:{first!r}, got fault:{second!r}"
                real = [w for p, w in mfound[b] if p == m["proc"] and w.endswith(mismatch)]
            elif fault := m.get("miss_fault"):
                real = [w for p, w in mfound[b] if p == m["proc"] and
                        (f": expected fault:{fault!r}, got val:" in w or
                         f": expected model fault {fault}, got val:" in w)]
            else:
                real = [w for p, w in mfound[b] if p != "*" and ": component " in w]
            if not real:
                stats["problems"].append(f"{case}: mutant {m['name']} survived in {b} ({mfound[b][:1]})")
            else:
                stats["mutants"] += 1
                say(f"MUTANT {case}/{m['name']} killed by {b}: {real[0]}")


def main() -> int:
    r = run(["odin", "build", ROOT / "ir" / "cmd", f"-out:{IR}", "-o:minimal", ATTR])
    if r.returncode != 0:
        say("FAIL: raven-ir does not build")
        return 1
    cases = sorted(p.name for p in CASES.iterdir() if (p / "calls.json").exists())
    if ARGS.only:
        cases = [c for c in cases if c in ARGS.only]
    if not cases or not BACKENDS:
        raise SystemExit("select at least one case and one backend")
    total = {"calls": 0, "unknown": [], "mutants": 0, "problems": []}
    for case in cases:
        start = time.monotonic()
        s = run_case(case)
        say(f"{case}: {time.monotonic() - start:.1f} s")
        total["calls"] += s["calls"]
        total["mutants"] += s["mutants"]
        total["unknown"] += s["unknown"]
        total["problems"] += s["problems"]
    for u in total["unknown"]:
        say("DIVERGENCE " + u)
    for p in total["problems"]:
        say("PROBLEM " + p)
    say(f"adversarial backends: {len(cases)} cases, {total['calls']} calls x {'+'.join(BACKENDS)}, "
        f"{len(total['unknown'])} divergences, {total['mutants']} mutant kills, {len(total['problems'])} problems")
    return int(bool(total["problems"] or total["unknown"]))


sys.exit(_scratch.finish(main()))
