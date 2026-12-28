#!/usr/bin/env python3
"""Self-verification of raven-ir's production kernel (ir/kernel).

Run as:  mise exec -- python3 tests/self/run.py [--fast]

Everything is a subprocess with an argument array (never a shell). The real `odin`, `lean`,
`bin/raven-ir` and `bin/raven-lean` are used; nothing is mocked. Logs and exit codes of every
step go to .raven/self/logs and a summary to .raven/self/evidence.json.

Steps
  1  raven-ir check ir/kernel                      the kernel is inside the verified fragment
  2  freshness: check-lean accepts the checked-in extraction; rejects a hand edit and a stale one
  3  odin test ir                                  native kernel vs i128 reference, wiring, emit_lean fixes
  4  Lean builds IrKernelExtracted + IrKernelProofs with -DwarningAsError=true (raven-lean olean)
  5  axiom audit in pure Lean (#print axioms for every theorem; only the three kernel axioms),
     source scan for proof shortcuts, raven-lean prove
  6  differential vectors: lean-vectors (ir evaluator) checked by real Lean on the extraction
  7  adversarial proofs rejected: sorry, custom axiom, native_decide, false theorem
  8  re-extracted source mutants of ir/kernel must break the proofs
  9  emit_lean regression fixtures extracted, compiled by Lean and checked against the evaluator
--fast skips steps 5's raven-lean prove and 8 (the slow ones).
"""

import concurrent.futures
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / ".raven" / "self"
LOGS = WORK / "logs"
OLEAN = WORK / "olean"
KERNEL_DIR = ROOT / "ir" / "kernel"
KERNEL_SRC = KERNEL_DIR / "kernel.odin"
EXTRACTED = ROOT / "proofs" / "self" / "IrKernelExtracted.lean"
PROOFS = ROOT / "proofs" / "self" / "IrKernelProofs.lean"
RAVEN_IR = str(ROOT / "bin" / "raven-ir")
RAVEN_LEAN = str(ROOT / "bin" / "raven-lean")
ATTR = "-custom-attribute:raven_checked,raven_wrap"
KERNEL_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
# Needles are assembled so that this file itself never contains a forbidden token verbatim.
FORBIDDEN = [
    "sor" + "ry",
    "adm" + "it",
    "axi" + "om ",
    "native" + "_decide",
    "implemented" + "_by",
    "@[extern",
    "@[csimp",
    "skipKernelTC",
    "unsafe",
]

EVIDENCE: list[dict] = []
FAILURES: list[str] = []


def tool_prefix() -> list[str]:
    return [] if shutil.which("lean") and shutil.which("odin") else ["mise", "exec", "--"]


def run(name: str, argv: list[str], *, env_extra: dict | None = None, cwd: Path = ROOT,
        timeout: int = 3000) -> tuple[int, str]:
    LOGS.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    env["RAVEN_LEAN_OLEAN"] = str(OLEAN)
    if env_extra:
        env.update(env_extra)
    argv = tool_prefix() + argv
    start = time.time()
    proc = subprocess.run(argv, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
    out = proc.stdout + proc.stderr
    log = LOGS / f"{name}.log"
    log.write_text(f"$ {' '.join(argv)}\nexit {proc.returncode}\n\n{out}")
    EVIDENCE.append({"step": name, "argv": argv, "exit": proc.returncode,
                     "seconds": round(time.time() - start, 1), "log": str(log.relative_to(ROOT))})
    return proc.returncode, out


def lean_path(*dirs: Path) -> str:
    return os.pathsep.join(str(d) for d in dirs)


def expect(name: str, ok: bool, detail: str = "") -> None:
    print(f"[{'ok' if ok else 'FAIL'}] {name}" + (f"  {detail}" if detail and not ok else ""), flush=True)
    if not ok:
        FAILURES.append(f"{name}: {detail}".strip())


def theorem_names(path: Path) -> list[str]:
    ns = path.stem
    return [f"{ns}.{m}" for m in re.findall(r"^theorem\s+([A-Za-z0-9_'.]+)", path.read_text(), re.M)]


# ------------------------------------------------------------------------- pure-Lean axiom audit

def axiom_audit(module: str, names: list[str], tag: str, search: str) -> tuple[bool, dict[str, list[str]], str]:
    """`#print axioms` for every name, from a file that imports `module`."""
    probe = WORK / f"audit_{tag}.lean"
    probe.write_text(f"import {module}\n" + "".join(f"#print axioms {n}\n" for n in names))
    rc, out = run(f"audit_{tag}", ["lean", str(probe)], env_extra={"LEAN_PATH": search})
    found: dict[str, list[str]] = {}
    for m in re.finditer(r"^'(.+)' depends on axioms: \[([^\]]*)\]", out, re.M):
        found[m.group(1)] = [a.strip() for a in m.group(2).split(",") if a.strip()]
    for m in re.finditer(r"^'(.+)' does not depend on any axioms", out, re.M):
        found[m.group(1)] = []
    ok = rc == 0 and all(n in found for n in names)
    return ok, found, out


def audit_is_clean(ok: bool, found: dict[str, list[str]]) -> bool:
    return ok and bool(found) and all(set(axs) <= KERNEL_AXIOMS for axs in found.values())


# ------------------------------------------------------------------------- mutants

MUTANTS = [
    ("m1_add_s_off_by_one", "eval_add_s signed overflow boundary off by one",
     "b > 0 && a > int_max_s(k) - b", "b > 0 && a >= int_max_s(k) - b"),
    ("m2_elide_div_minus_one", "can_elide_div_guard_s forgets the -1 divisor",
     "rhs_is_lit && rhs_lit != 0 && (!int_signed(k) || rhs_lit != -1)", "rhs_is_lit && rhs_lit != 0"),
    ("m3_shl_u_count_equals_width", "eval_shl_u accepts count == width",
     "count >= u64(int_bits(k)) {\n        return Unsigned_Result{value = 0, fault = .Shift_Range}\n    }\n    return Unsigned_Result{value = wrap_u(k, a << count)",
     "count > u64(int_bits(k)) {\n        return Unsigned_Result{value = 0, fault = .Shift_Range}\n    }\n    return Unsigned_Result{value = wrap_u(k, a << count)"),
    ("m4_tx_commits_faulted", "tx_result_state returns the working copy after a fault",
     "    if tx_should_commit(tx) {\n        return tx.working\n    }\n    return tx.committed",
     "    if tx_should_commit(tx) {\n        return tx.working\n    }\n    return tx.working"),
    ("m5_mul_fits_strict", "mul_fits rejects a product equal to the limit",
     "ub == 0 || ua <= limit / ub", "ub == 0 || ua < limit / ub"),
]


EXPECTED_BREAKS = {
    "m1_add_s_off_by_one": "eval_add_s_checked",
    "m2_elide_div_minus_one": "not_elide_div_minus_one",
    "m3_shl_u_count_equals_width": "eval_shl_u_spec",
    "m4_tx_commits_faulted": "tx_fault_rolls_back",
    "m5_mul_fits_strict": "mul_fits_exact",
}


def proof_failure(output: str, theorem: str) -> int | None:
    """Only count proof diagnostics in the intended declaration."""
    lines = PROOFS.read_text().splitlines()
    for location, message in re.findall(r"IrKernelProofs\.lean:(\d+):\d+: error: ([^\n]+)", output):
        if not message.startswith(("omega could not prove", "Tactic ", "`simp` made no progress", "unsolved goals")):
            continue
        for line in reversed(lines[:int(location)]):
            if re.match(r"^(?:theorem|def|structure|inductive|namespace|end)\b", line):
                if line.startswith(f"theorem {theorem} "):
                    return int(location)
                break
    return None


def run_mutant(mut) -> tuple[str, bool, str]:
    name, what, old, new = mut
    src = KERNEL_SRC.read_text()
    if src.count(old) != 1:
        return name, False, f"mutation anchor occurs {src.count(old)} times"
    d = WORK / "mut" / name
    if d.exists():
        shutil.rmtree(d)
    (d / "kernel").mkdir(parents=True)
    (d / "proofs" / "self").mkdir(parents=True)
    (d / "olean" / "proofs" / "self").mkdir(parents=True)
    (d / "kernel" / "kernel.odin").write_text(src.replace(old, new))
    ext = d / "proofs" / "self" / "IrKernelExtracted.lean"
    rc, out = run(f"{name}_extract", [RAVEN_IR, "extract-lean", "--module", "IrKernel", str(d / "kernel"), "-o", str(ext)])
    if rc != 0:
        return name, False, "mutant did not extract: " + out[-300:]
    rc, out = run(f"{name}_ext_compile", ["lean", "-DwarningAsError=true", f"--root={d}", "-o",
                  str(d / "olean" / "proofs" / "self" / "IrKernelExtracted.olean"), str(ext)])
    if rc != 0:
        return name, False, "mutant extraction does not compile: " + out[-300:]
    shutil.copy(PROOFS, d / "proofs" / "self" / "IrKernelProofs.lean")
    rc, out = run(f"{name}_proofs", ["lean", "-DwarningAsError=true", f"--root={d}",
                  str(d / "proofs" / "self" / "IrKernelProofs.lean")],
                  env_extra={"LEAN_PATH": lean_path(d / "olean", OLEAN)})
    theorem = EXPECTED_BREAKS[name]
    line = proof_failure(out, theorem)
    if rc != 1 or line is None:
        return name, False, f"{what}: expected {theorem} to fail, exit {rc}: {out[-400:]}"
    return name, True, f"{what}: {theorem} failed on line {line}"


# ------------------------------------------------------------------------- fixtures

FIXTURES = {
    "shadow_suffix_param": """package p
f :: proc(x: u8, x_2: u8) -> u8 {
    {
        x: u8 = 1
        return x + x_2
    }
}
""",
    "state_named_like_type": """package p
Mode :: enum u8 { A, B }
S :: struct { m: Mode }
step :: proc(Mode: ^S) {
    Mode.m = .B
}
""",
    "exhaustive_switch_dead_default": """package p
Mode :: enum u8 { A, B }
f :: proc(m: Mode) -> u8 {
    r: u8 = 0
    switch m {
    case .A:
        return 1
    case .B:
        return 2
    case:
        r = 3
    }
    return r + 9
}
""",
}


def run_fixture(name: str, src: str) -> tuple[str, bool, str]:
    d = WORK / "fixtures" / name
    if d.exists():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    odin = d / "p.odin"
    odin.write_text(src)
    ext = d / "Fixture.lean"
    steps = [
        ("extract", [RAVEN_IR, "extract-lean", "--module", "P", str(odin), "-o", str(ext)], None),
        ("build", ["lean", "-DwarningAsError=true", f"--root={d}", "-o", str(d / "Fixture.olean"), str(ext)], None),
        ("vectors", [RAVEN_IR, "lean-vectors", "--module", "P", "--import", "Fixture", "--seed", "3",
                     "--count", "24", str(odin), "-o", str(d / "Vectors.lean")], None),
        ("check", ["lean", "-DwarningAsError=true", str(d / "Vectors.lean")], {"LEAN_PATH": str(d)}),
    ]
    for step, argv, env in steps:
        rc, out = run(f"fixture_{name}_{step}", argv, env_extra=env)
        if rc != 0:
            return name, False, f"{step} failed: {out[-400:]}"
    return name, True, "extracted, compiled with -DwarningAsError=true, vectors agree with the evaluator"


# ------------------------------------------------------------------------- main

_lean_path = None


def load_local_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    bytecode = sys.dont_write_bytecode
    try:
        sys.dont_write_bytecode = True
        spec.loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = bytecode
    return module


def main() -> int:
    global _lean_path
    toolchain = subprocess.check_output(["mise", "where", "github:leanprover/lean4"], text=True).strip()
    if _lean_path is None:
        _lean_path = load_local_module("raven_lean_path", ROOT / "tests" / "_lean_path.py")
    _lean_path.pin_lean_path(os.environ, toolchain, ROOT)
    fast = "--fast" in sys.argv
    if fast and "--update-lock" in sys.argv:
        sys.exit("Updating the semantic lock requires the full self-verification suite")
    WORK.mkdir(parents=True, exist_ok=True)
    OLEAN.mkdir(parents=True, exist_ok=True)

    # 0 -----------------------------------------------------------------------------------
    rc, out = run("version_lean", ["lean", "--version"])
    expect("0a Lean 4.36 toolchain", rc == 0 and "4.36" in out, out[-200:])
    rc, out = run("version_odin", ["odin", "version"])
    expect("0b Odin toolchain", rc == 0, out[-200:])

    # 1 -----------------------------------------------------------------------------------
    rc, out = run("kernel_check", [RAVEN_IR, "check", "ir/kernel"])
    expect("1 raven-ir check ir/kernel (fragment + real odin check)", rc == 0, out[-300:])

    # 2 -----------------------------------------------------------------------------------
    rc, out = run("check_lean_fresh", [RAVEN_IR, "check-lean", "--module", "IrKernel", "ir/kernel", str(EXTRACTED)])
    expect("2a checked-in extraction is the current extraction of ir/kernel", rc == 0, out[-300:])
    tamper = WORK / "tamper" / "IrKernelExtracted.lean"
    tamper.parent.mkdir(parents=True, exist_ok=True)
    text = EXTRACTED.read_text()
    tamper.write_text(text.replace("(8 : UInt8)", "(9 : UInt8)", 1))
    rc, out = run("check_lean_tampered", [RAVEN_IR, "check-lean", "--module", "IrKernel", "ir/kernel", str(tamper)])
    expect("2b hand-edited extraction is rejected", rc == 1 and tamper.read_text() != text, f"exit {rc}")
    stale_dir = WORK / "stale" / "kernel"
    stale_dir.mkdir(parents=True, exist_ok=True)
    (stale_dir / "kernel.odin").write_text(KERNEL_SRC.read_text().replace("return 8", "return 8 // changed", 1))
    rc, out = run("check_lean_stale", [RAVEN_IR, "check-lean", "--module", "IrKernel", str(stale_dir), str(EXTRACTED)])
    expect("2c extraction of a changed kernel.odin is stale", rc == 1, f"exit {rc}: {out[-200:]}")

    # 3 -----------------------------------------------------------------------------------
    rc, out = run("odin_test_ir", ["odin", "test", "ir", ATTR, f"-out:{WORK / 'ir_test'}"])
    expect("3 odin test ir (kernel vs i128 reference, wiring, fixes)", rc == 0 and "All tests were successful" in out, out[-500:])

    # 4 -----------------------------------------------------------------------------------
    rc, out = run("lean_build_proofs", [RAVEN_LEAN, "olean", str(PROOFS.relative_to(ROOT))], timeout=3000)
    expect("4 Lean builds IrKernelExtracted + IrKernelProofs (-DwarningAsError=true, definition audit)", rc == 0, out[-800:])
    if rc != 0:
        return finish()

    # 5 -----------------------------------------------------------------------------------
    names = theorem_names(PROOFS)
    expect("5a proof module has theorems", len(names) >= 60, f"{len(names)} theorems")
    scan_bad = []
    for path in [EXTRACTED, PROOFS]:
        stripped = re.sub(r"/-.*?-/", "", path.read_text(), flags=re.S)
        stripped = re.sub(r"--.*", "", stripped)
        for needle in FORBIDDEN:
            if needle in stripped:
                scan_bad.append(f"{path.name}: {needle!r}")
    expect("5b no proof shortcut tokens in the proof sources", not scan_bad, "; ".join(scan_bad))
    ok, found, out = axiom_audit("proofs.self.IrKernelProofs", names, "kernel", lean_path(OLEAN))
    expect("5c #print axioms: every theorem uses only propext/Classical.choice/Quot.sound",
           audit_is_clean(ok, found), out[-600:])
    ok2, found2, out2 = axiom_audit("proofs.self.IrKernelExtracted",
                                    [f"IrKernel.{n}" for n in ("int_bits", "wrap_s", "eval_add_s", "eval_mul_s", "tx_result_state")],
                                    "extracted", lean_path(OLEAN))
    expect("5d extracted kernel definitions use only kernel axioms", audit_is_clean(ok2, found2), out2[-300:])
    obligations = set(re.findall(r"^def (\w+_no_fault) ", EXTRACTED.read_text(), re.M))
    discharged = {name.split(".")[-1].removesuffix("_all") for name in names
                  if name.endswith("_no_fault_all") and name in found}
    expect("5e every generated *_no_fault obligation has an audited theorem",
           len(obligations) >= 11 and discharged == obligations,
           f"missing {obligations - discharged}, stale {discharged - obligations}")
    if not fast:
        rc, out = run("raven_lean_prove", [RAVEN_LEAN, "prove", str(PROOFS.relative_to(ROOT))], timeout=3000)
        expect("5f raven-lean prove proofs/self/IrKernelProofs.lean", rc == 0, out[-500:])

    # 6 -----------------------------------------------------------------------------------
    vec = WORK / "ir_kernel_vectors.lean"
    rc, out = run("lean_vectors_gen", [RAVEN_IR, "lean-vectors", "--module", "IrKernel", "--import", "proofs.self.IrKernelExtracted",
                                       "--seed", "1", "--count", "64", "ir/kernel", "-o", str(vec)])
    expect("6a lean-vectors generated from the IR evaluator", rc == 0 and vec.exists(), out[-300:])
    guards = len(re.findall(r"^#guard", vec.read_text(), re.M)) if vec.exists() else 0
    rc, out = run("lean_vectors_check", ["lean", "-DwarningAsError=true", str(vec)], env_extra={"LEAN_PATH": lean_path(OLEAN)})
    expect(f"6b real Lean evaluates {guards} #guard vectors on the extraction", rc == 0 and guards > 500, out[-500:])

    # 7 -----------------------------------------------------------------------------------
    adv = WORK / "adv"
    adv.mkdir(exist_ok=True)
    hdr = "import proofs.self.IrKernelExtracted\nopen IrKernel\n"
    cases = {
        "with_sorry": hdr + "theorem t : eval_div_u 1 0 = none := by\n  " + "sor" + "ry\n",
        "custom_axiom": hdr + "ax" + "iom evil : eval_div_u 1 0 = none\ntheorem t : eval_div_u 1 0 = none := evil\n",
        "native_decide": hdr + "theorem t : (int_bits Int_Kind.I8).toNat = 8 := by native" + "_decide\n",
        "false_theorem": hdr + "theorem t : (int_bits Int_Kind.I8).toNat = 9 := by decide\n",
    }
    for case, body in cases.items():
        f = adv / f"{case}.lean"
        f.write_text(body)
        rc, out = run(f"adv_{case}", ["lean", "-DwarningAsError=true", str(f)], env_extra={"LEAN_PATH": lean_path(OLEAN)})
        if case in ("with_sorry", "false_theorem"):
            expect(f"7 {case} is rejected by Lean", rc != 0 and re.search(r"\.lean:\d+:\d+: error", out) is not None, out[-200:])
        else:
            # plain Lean accepts it; the #print axioms audit must flag it.
            expect(f"7 {case} is accepted by plain Lean (so the audit is what catches it)", rc == 0, out[-200:])
            md = adv / f"{case}_mod"
            md.mkdir(exist_ok=True)
            shutil.copy(f, md / "Adv.lean")
            rc3, out3 = run(f"adv_{case}_olean", ["lean", f"--root={md}", "-o", str(md / "Adv.olean"), str(md / "Adv.lean")],
                            env_extra={"LEAN_PATH": lean_path(OLEAN)})
            ok3, found3, out3 = axiom_audit("Adv", ["t"], f"adv_{case}", lean_path(md, OLEAN))
            expect(f"7 {case} is flagged by the #print axioms audit",
                   rc3 == 0 and ok3 and not audit_is_clean(ok3, found3), str(found3))

    # 9 (cheap, before the slow mutants) --------------------------------------------------
    for name, src in FIXTURES.items():
        n, good, detail = run_fixture(name, src)
        expect(f"9 fixture {n}: {detail}", good, detail)

    # 8 -----------------------------------------------------------------------------------
    if not fast:
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
            for name, broke, detail in pool.map(run_mutant, MUTANTS):
                expect(f"8 mutant {name} breaks the proofs ({detail})", broke, detail)
    semantics = load_local_module("semantics", Path(__file__).resolve().with_name("semantics.py"))
    semantics.check(sys.modules[__name__], fast, update_lock="--update-lock" in sys.argv)
    return finish()


def finish() -> int:
    (WORK / "evidence.json").write_text(json.dumps({"steps": EVIDENCE, "failures": FAILURES}, indent=1))
    if FAILURES:
        print(f"\n{len(FAILURES)} failure(s); logs in {LOGS.relative_to(ROOT)}", flush=True)
        return 1
    print(f"\nall self-verification steps passed ({len(EVIDENCE)} commands, logs in {LOGS.relative_to(ROOT)})", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
