#!/usr/bin/env python3
"""Adversarial review harness for the advanced fragment (stages 10-14): frontend, IR and evaluator.

Run from the repository root:

    mise exec -- python3 -I tests/adversarial/advanced/run.py [CASE_ID...]

Every directory under cases/ is one fixture:

    case.odin    the program under test; must pass the production gate (`odin check -file -no-entry-point`)
    meta.json    {"kind": "finding" | "control" | "reject", "id", "severity", "title", ...}
    calls.txt    the calls the probe runs through the production evaluator (finding, control)
    native.odin  `main` of the same package: the same calls on the compiled program (finding, control)

Per fixture the harness compares, label by label, the evaluator (probe/main.odin, built against the production
`ir` package) with the native program built at -o:none. A `trap_*` label runs natively in its own process and
counts as `FAULT` when the process dies; the evaluator must then fault too (any kind).

    finding  PASS when the frontend rejects the program or every label agrees, DEFECT while a label diverges.
             Labels starting with `c_` are positive controls of that fixture: if one diverges the result is BROKEN.
             With "must_reject": true there is no native side: DEFECT while the frontend accepts the program.
    control  every label must agree; a divergence is a DEFECT (a regression nobody has triaged).
    reject   valid Odin outside the fragment: the frontend must reject it with meta["code"], else DEFECT.

Exit status: 0 no defect, 1 at least one DEFECT, 2 the harness could not measure (BROKEN).
The complete log is written to .raven/fable-advanced.XXXXXX/run.log; retained on failure or opt-in.
"""

import json
import pathlib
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

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[2]
CASES = HERE / "cases"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
COLL = ["-collection:raven=tests/parity_native", "-collection:adv=tests/adversarial/advanced/lib"]
# the collection the production gate (bin/raven-ir) passes
GATE_COLL = ["-collection:raven=tests/parity_native"]
TIMEOUT = 120


class Log:
    def __init__(self, path):
        self.path = path
        self.fh = open(path, "w", encoding="utf-8")

    def write(self, text="", echo=False):
        self.fh.write(text + "\n")
        self.fh.flush()
        if echo:
            print(text, flush=True)


def run(log, argv, timeout=TIMEOUT):
    """Run argv (an argument array, never a shell). Returns (status, stdout, stderr); status None on a timeout."""
    log.write("$ " + " ".join(str(a) for a in argv))
    try:
        p = subprocess.run([str(a) for a in argv], cwd=ROOT, capture_output=True, text=True, timeout=timeout, check=False)
    except subprocess.TimeoutExpired:
        log.write("  -> timeout after %ds" % timeout)
        return None, "", ""
    for name, text in (("stdout", p.stdout), ("stderr", p.stderr)):
        if text:
            log.write("  %s:" % name)
            for line in text.splitlines():
                log.write("    " + line)
    log.write("  -> exit %d" % p.returncode)
    return p.returncode, p.stdout, p.stderr


def labels_of(calls_path):
    out = []
    for raw in calls_path.read_text(encoding="utf-8").splitlines():
        toks = raw.split()
        if not toks or toks[0].startswith("#") or toks[0] == "opts":
            continue
        out.append(toks[0])
    return out


def by_label(text):
    out = {}
    for line in text.splitlines():
        toks = line.split()
        if toks:
            out[toks[0]] = line
    return out


def normalise(line):
    toks = line.split()
    if len(toks) >= 2 and toks[1] == "FAULT":
        return toks[0] + " FAULT"
    return line


def check_case(log, rundir, probe, case):
    """Returns (verdict, detail) with verdict in PASS, DEFECT, BROKEN."""
    meta = json.loads((case / "meta.json").read_text(encoding="utf-8"))
    kind = meta["kind"]
    src = case / "case.odin"
    rel = src.relative_to(ROOT)

    st, _, _ = run(log, ["odin", "check", rel, "-file", "-no-entry-point", *GATE_COLL, ATTR])
    if st != 0:
        return "BROKEN", "the fixture does not pass the production `odin check` gate"

    calls = case / "calls.txt"
    if not calls.exists():
        calls = rundir / "empty.calls"
        calls.write_text("", encoding="utf-8")
    st, out, _ = run(log, [probe, rel, calls])
    if st == 3:
        codes = sorted({l.split()[1] for l in out.splitlines() if l.startswith("DIAG ")})
        if kind == "reject":
            if meta["code"] in codes:
                return "PASS", "rejected with " + meta["code"]
            return "DEFECT", "rejected with %s, expected %s" % (",".join(codes), meta["code"])
        if kind == "finding":
            return "PASS", "now rejected by the frontend (%s)" % ",".join(codes)
        return "DEFECT", "a control program is rejected (%s)" % ",".join(codes)
    if st == 2:
        return "BROKEN", "the probe could not run the fixture (see the log)"
    crashed = st != 0
    if kind == "reject":
        return "DEFECT", "accepted; expected %s" % meta["code"]
    if kind == "finding" and meta.get("must_reject"):
        return "DEFECT", "accepted by the frontend" + (" and the evaluator crashed" if crashed else "")
    ev = by_label(out)

    # ir/json.odin: the dump of an accepted module is valid JSON and deterministic
    j1 = run(log, [probe, rel, "--json"])
    j2 = run(log, [probe, rel, "--json"])
    try:
        doc = json.loads(j1[1])
    except ValueError as exc:
        return "DEFECT", "module_to_json is not valid JSON: %s" % exc
    if j1[0] != 0 or j1[1] != j2[1] or not isinstance(doc, dict):
        return "DEFECT", "module_to_json is not deterministic"

    binary = rundir / (case.name + ".bin")
    checks = "true" if meta.get("runtime_checks") else "false"
    st, _, _ = run(log, ["odin", "build", case.relative_to(ROOT), "-out:" + str(binary), "-o:none", *COLL, ATTR,
                         "-define:RAVEN_RUNTIME_CHECKS=" + checks])
    if st != 0:
        return "BROKEN", "the native program does not build"
    st, out, _ = run(log, [binary])
    if st != 0:
        return "BROKEN", "the native program failed outside a trap_* label (exit %s)" % st
    nat = by_label(out)
    labels = labels_of(calls)
    for label in labels:
        if label.startswith("trap_"):
            st, out, _ = run(log, [binary, label])
            if st is None:
                return "BROKEN", "native %s timed out" % label
            if st != 0:
                nat[label] = label + " FAULT"
            else:
                nat.update(by_label(out))

    diverging, controls_bad = [], []
    for label in labels:
        e = normalise(ev.get(label, label + " <no evaluator output>"))
        n = normalise(nat.get(label, label + " <no native output>"))
        if "<no native output>" in n:
            return "BROKEN", "native.odin prints nothing for label %s" % label
        agree = e == n
        log.write("  %s %s" % ("==" if agree else "!=", label))
        log.write("       native    %s" % n)
        log.write("       evaluator %s" % ev.get(label, "<none>"))
        if not agree:
            (controls_bad if label.startswith("c_") else diverging).append((label, n, ev.get(label, "<none>")))
    if kind == "finding" and controls_bad:
        return "BROKEN", "control label(s) diverge: " + ", ".join(l for l, _, _ in controls_bad)
    bad = diverging + controls_bad
    if not bad:
        if crashed:
            return "DEFECT", "the evaluator crashed"
        return "PASS", "%d label(s) agree with native Odin" % len(labels)
    detail = "; ".join("%s: native `%s`, evaluator `%s`" % (l, n.split(" ", 1)[-1], e.split(" ", 1)[-1]) for l, n, e in bad)
    return "DEFECT", detail


def main(argv):
    (ROOT / ".raven").mkdir(exist_ok=True)
    rundir = pathlib.Path((_scratch := Scratch(ROOT / ".raven", "fable-advanced.")).path)
    log = Log(rundir / "run.log")
    wanted = set(argv[1:])
    probe = rundir / "probe"
    st, _, err = run(log, ["odin", "build", "tests/adversarial/advanced/probe", "-out:" + str(probe), "-o:minimal", ATTR], timeout=600)
    if st != 0:
        log.write("BROKEN P0: the probe does not build against the production ir package\n" + err, echo=True)
        log.fh.close()
        status = _scratch.finish(2)
        print(f"exit {status}")
        return status
    log.write("PASS    P0 probe builds against the production ir package", echo=True)

    counts = {"PASS": 0, "DEFECT": 0, "BROKEN": 0}
    for case in sorted(p for p in CASES.iterdir() if p.is_dir()):
        if wanted and case.name not in wanted:
            continue
        meta = json.loads((case / "meta.json").read_text(encoding="utf-8"))
        log.write("\n=== %s (%s %s) ===" % (case.name, meta["kind"], meta.get("id", "")))
        try:
            verdict, detail = check_case(log, rundir, probe, case)
        except Exception as exc:  # a harness bug must never look like a pass
            verdict, detail = "BROKEN", "harness error: %r" % (exc,)
        counts[verdict] += 1
        sev = (" [%s]" % meta["severity"]) if meta.get("severity") and verdict == "DEFECT" else ""
        log.write("%-7s %s %s%s: %s" % (verdict, meta.get("id", "-"), case.name, sev, detail), echo=True)

    status = 2 if counts["BROKEN"] else 1 if counts["DEFECT"] else 0
    log.write("\n%d pass, %d defect, %d broken" % (counts["PASS"], counts["DEFECT"], counts["BROKEN"]), echo=True)
    log.fh.close()
    status = _scratch.finish(status)
    print(f"exit {status}")
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv))
