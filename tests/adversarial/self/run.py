#!/usr/bin/env python3
"""Adversarial review of Raven's Lean self-verification (impl-plans/self*.md).

Run as:  mise exec -- python3 tests/adversarial/self/run.py [--only ID[,ID...]] [--jobs N] [--list]
         mise exec -- python3 tests/adversarial/self/run.py --report      (aggregate stored results)

Independent of tests/self: it has its own runner, its own Lean build of proofs/self and its own
whole-environment axiom audit.  The gate under test (tests/self/run.py) is only ever *executed*,
as a subprocess, inside a shadow copy of the checkout under .raven/self/adversarial/shadow/, where
a proof or a production source has been mutated.  Nothing outside .raven/self/adversarial is
written; every subprocess is an argument array (no shell).

Every check states the behaviour we want.  A check is one of
  control  must hold, otherwise this harness (not Raven) is broken;
  probe    a property the self-verification claims or needs; a probe that does not hold is a
           FINDING and makes the run exit 1.

Groups
  lean      L0 build of proofs/self with -DwarningAsError=true, L1 audit of every declaration,
            L2 do the "production linkage" theorems mention the model function they link?
  diverge   real raven-ir on adversarial Odin: evaluator vectors vs generated Lean, name capture
  controls  shadow gate: pristine passes, the lock trips, a model bug and a smuggled axiom fail
  vacuity   shadow gate after --update-lock: weakened theorems / drifted model must still fail
  source    shadow gate + `odin test ir` on mutated production sources (worker rebuilt from them)
"""

import concurrent.futures
import importlib.util
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]

_lean_path_spec = importlib.util.spec_from_file_location("raven_lean_path", ROOT / "tests" / "_lean_path.py")
_lean_path = importlib.util.module_from_spec(_lean_path_spec)
_lean_path_bytecode = sys.dont_write_bytecode
try:
    sys.dont_write_bytecode = True
    _lean_path_spec.loader.exec_module(_lean_path)
finally:
    sys.dont_write_bytecode = _lean_path_bytecode

WORK = ROOT / ".raven" / "self" / "adversarial"
LOGS = WORK / "logs"
RESULTS = WORK / "results"
OLEAN = WORK / "olean"
SHADOWS = WORK / "shadow"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
PROOF_MODULES = ["IrKernelExtracted", "IrKernelProofs", "IrSemantics", "NameFreshness", "KernelLink"]
ALLOWED_AXIOMS = ["propext", "Classical.choice", "Quot.sound"]

_lock = threading.Lock()
COMMANDS: list[dict] = []
CHECKS: list[dict] = []


# ----------------------------------------------------------------------------- plumbing

def lean_distribution() -> str:
    """The mise-installed Lean (a bare `lean` may be an elan shim without a toolchain)."""
    try:
        proc = subprocess.run(["mise", "where", "github:leanprover/lean4"], cwd=ROOT,
                              capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    distribution = proc.stdout.strip()
    if proc.returncode == 0 and distribution and (Path(distribution) / "bin" / "lean").exists():
        return distribution
    return ""


def prepare_lean_tool_path() -> str | None:
    env = dict(os.environ)
    _lean_path.pin_lean_path(env, lean_distribution(), ROOT)
    return env.get("PATH")


LEAN_TOOL_PATH = prepare_lean_tool_path()


def run(name: str, argv: list[str], *, cwd: Path = ROOT, env_extra: dict | None = None,
        timeout: int = 3000) -> tuple[int, str]:
    LOGS.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    if LEAN_TOOL_PATH is None:
        env.pop("PATH", None)
    else:
        env["PATH"] = LEAN_TOOL_PATH
    if env_extra:
        env.update(env_extra)
    if cwd.resolve().parent == SHADOWS.resolve():
        env.pop("RAVEN_BUILD_ROOT", None)
        env.pop("RAVEN_RUN_DIR", None)
        env["XDG_CONFIG_HOME"] = str(cwd.resolve() / ".shadow-config")
    start = time.time()
    try:
        proc = subprocess.run(argv, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
        rc, out = proc.returncode, proc.stdout + proc.stderr
    except subprocess.TimeoutExpired as exc:
        rc, out = 124, f"TIMEOUT after {timeout}s\n{exc.stdout or ''}{exc.stderr or ''}"
    log = LOGS / f"{name}.log"
    log.write_text(f"$ {' '.join(argv)}\ncwd {cwd}\nexit {rc}\n\n{out}")
    with _lock:
        COMMANDS.append({"step": name, "argv": argv, "cwd": str(cwd), "exit": rc,
                         "seconds": round(time.time() - start, 1), "log": str(log.relative_to(ROOT))})
    return rc, out


def record(cid: str, kind: str, want: str, ok: bool, detail: str = "", note: str = "") -> None:
    """kind: control | probe.  `ok` means the wanted behaviour was observed."""
    status = "ok" if ok else ("FINDING" if kind == "probe" else "BROKEN")
    with _lock:
        CHECKS.append({"id": cid, "kind": kind, "want": want, "ok": ok, "detail": detail, "note": note})
        line = f"[{status}] {cid} ({kind}) {want}"
        if detail and not ok:
            line += f"\n         observed: {detail}"
        if note:
            line += f"\n         note: {note}"
        print(line, flush=True)


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def replace_once(text: str, old: str, new: str, where: str) -> str:
    if text.count(old) != 1:
        raise RuntimeError(f"mutation anchor occurs {text.count(old)} times in {where}: {old[:60]!r}")
    return text.replace(old, new)


# ----------------------------------------------------------------------------- L0: own Lean build

def build_proofs() -> bool:
    """Compile proofs/self into our own olean directory (cached by source hash)."""
    dest = OLEAN / "proofs" / "self"
    dest.mkdir(parents=True, exist_ok=True)
    stamp = OLEAN / "stamp.json"
    now = {m: sha(ROOT / "proofs" / "self" / f"{m}.lean") for m in PROOF_MODULES}
    cached = stamp.exists() and json.loads(stamp.read_text()) == now and all((dest / f"{m}.olean").exists() for m in PROOF_MODULES)
    if not cached:
        if stamp.exists():
            stamp.unlink()
        for m in PROOF_MODULES:
            rc, out = run(f"L0_build_{m}", ["lean", "-DwarningAsError=true", f"--root={ROOT}", "-o", str(dest / f"{m}.olean"),
                                            str(ROOT / "proofs" / "self" / f"{m}.lean")], env_extra={"LEAN_PATH": str(OLEAN)})
            if rc != 0:
                record("L0", "control", "real Lean compiles proofs/self/*.lean with -DwarningAsError=true", False, f"{m}: {out[-600:]}")
                return False
        stamp.write_text(json.dumps(now, indent=1))
    record("L0", "control", "real Lean compiles the 5 modules of proofs/self with -DwarningAsError=true (independent build)",
           True, note="cached build reused (sources unchanged)" if cached else "")
    return True


# ----------------------------------------------------------------------------- L1 / L2: Lean meta checks

AUDIT_LEAN = """import Lean
import proofs.self.KernelLink
import proofs.self.NameFreshness
open Lean Elab Command

/-- Every declaration (not only `theorem` lines a regex can see) of the self-verification modules. -/
def advMods : List Name := [`proofs.self.IrKernelExtracted, `proofs.self.IrKernelProofs,
  `proofs.self.IrSemantics, `proofs.self.NameFreshness, `proofs.self.KernelLink]
def advAllowed : List Name := [``propext, ``Classical.choice, ``Quot.sound]

#eval show CommandElabM Unit from do
  let env ← getEnv
  let decls := env.constants.fold (init := (#[] : Array (Name × ConstantInfo))) fun acc n ci =>
    match env.getModuleIdxFor? n with
    | some idx => if advMods.contains env.header.moduleNames[idx.toNat]! then acc.push (n, ci) else acc
    | none => acc
  let mut thms := 0
  let mut bad : Array String := #[]
  for (n, ci) in decls do
    match ci with
    | .thmInfo _ => thms := thms + 1
    | .axiomInfo _ => bad := bad.push s!"{n} is an axiom"
    | _ => pure ()
    let axs ← collectAxioms n
    for a in axs do
      unless advAllowed.contains a do bad := bad.push s!"{n} depends on {a}"
  IO.println s!"ADV_AUDIT decls={decls.size} theorems={thms} bad={bad.size}"
  for b in bad do IO.println s!"ADV_BAD {b}"
"""

# theorem -> the model constant the documentation says it links to production
LINK_CLAIMS = [
    ("KernelLink.link_add_s", "IrSemantics.arith"), ("KernelLink.link_mul_u", "IrSemantics.arith"),
    ("KernelLink.link_div_s", "IrSemantics.arith"), ("KernelLink.link_rem_u", "IrSemantics.arith"),
    ("KernelLink.link_shl_s", "IrSemantics.arith"), ("KernelLink.link_shr_u", "IrSemantics.arith"),
    ("KernelLink.elide_div_s_agrees", "IrSemantics.elidable"), ("KernelLink.elide_shift_u_agrees", "IrSemantics.elidable"),
    *[(f"KernelLink.commit_rule_{event}", f"IrSemantics.{target}")
      for event in ("fault", "return", "fallthrough") for target in ("callProc", "exec")],
]

LINK_LEAN_HEAD = """import Lean
import proofs.self.KernelLink
open Lean Elab Command

/-- Does `thm` (statement or proof, transitively through this project's own declarations)
mention `target`? -/
partial def advReaches (env : Environment) (target : Name) (fuel : Nat) (seen : NameSet) (n : Name) : Bool × NameSet :=
  if n == target then (true, seen)
  else if seen.contains n || fuel == 0 then (false, seen)
  else
    let seen := seen.insert n
    match env.find? n with
    | none => (false, seen)
    | some ci =>
      -- only walk through declarations of proofs/self (the core library cannot mention the model)
      let own := match env.getModuleIdxFor? n with
        | some idx => (`proofs.self).isPrefixOf env.header.moduleNames[idx.toNat]!
        | none => false
      if !own then (false, seen)
      else
        let used := ci.type.getUsedConstants ++ (match ci.value? (allowOpaque := true) with | some v => v.getUsedConstants | none => #[])
        used.foldl (init := (false, seen)) fun (hit, s) c =>
          if hit then (hit, s) else advReaches env target (fuel - 1) s c

def advCheck (thm target : Name) : CommandElabM Unit := do
  let env ← getEnv
  if (env.find? thm).isNone then
    IO.println s!"ADV_LINK {thm} {target} missing"
  else
    let (hit, _) := advReaches env target 100000 {} thm
    IO.println s!"ADV_LINK {thm} {target} {hit}"
"""


def group_lean() -> None:
    if not build_proofs():
        return
    probe = WORK / "lean" / "Audit.lean"
    probe.parent.mkdir(parents=True, exist_ok=True)
    probe.write_text(AUDIT_LEAN)
    rc, out = run("L1_audit_all_declarations", ["lean", str(probe)], env_extra={"LEAN_PATH": str(OLEAN)})
    m = re.search(r"^ADV_AUDIT decls=(\d+) theorems=(\d+) bad=(\d+)$", out, re.M)
    bad = re.findall(r"^ADV_BAD (.*)$", out, re.M)
    ok = rc == 0 and m is not None and int(m.group(3)) == 0 and int(m.group(2)) >= 170
    record("L1", "probe", "every declaration of the 5 proof modules (theorems, defs, instances, private and generated ones) "
           "depends only on propext / Classical.choice / Quot.sound and none is an axiom",
           ok, (m.group(0) if m else out[-400:]) + (" " + "; ".join(bad[:5]) if bad else ""),
           note=m.group(0) if (m and ok) else "")

    # positive control of the audit: a declaration with a smuggled axiom must be reported
    ctl = WORK / "lean" / "AuditControl.lean"
    ctl.write_text("import Lean\nopen Lean Elab Command\nax" + "iom adv_bad : (1 : Nat) = 2\n"
                   "theorem adv_t : (1 : Nat) = 2 := adv_bad\n"
                   "theorem adv_n : (2 : Nat) + 2 = 4 := by native" + "_decide\n"
                   "#eval show CommandElabM Unit from do\n"
                   "  for n in [``adv_t, ``adv_n] do\n"
                   "    let axs ← collectAxioms n\n"
                   "    IO.println s!\"ADV_CTL {n} {axs.toList}\"\n")
    rc, out = run("L1_audit_control", ["lean", str(ctl)], env_extra={"LEAN_PATH": str(OLEAN)})
    t = re.search(r"^ADV_CTL adv_t (.*)$", out, re.M)
    n = re.search(r"^ADV_CTL adv_n (.*)$", out, re.M)
    record("L1c", "control", "collectAxioms reports a custom axiom and the native-evaluation axioms (the audit can fail)",
           rc == 0 and t is not None and "adv_bad" in t.group(1) and n is not None
           and re.search(r"ofReduceBool|trustCompiler|native_decide", n.group(1)) is not None, out[-400:])

    link = WORK / "lean" / "Link.lean"
    link.write_text(LINK_LEAN_HEAD + "".join(f"#eval advCheck `{t} `{c}\n" for t, c in LINK_CLAIMS))
    rc, out = run("L2_link_dependencies", ["lean", str(link)], env_extra={"LEAN_PATH": str(OLEAN)})
    seen = {(a, b): c for a, b, c in re.findall(r"^ADV_LINK (\S+) (\S+) (\S+)$", out, re.M)}
    arith = [(t, c) for t, c in LINK_CLAIMS if c != "IrSemantics.callProc"]
    record("L2c", "control", "the arithmetic and elision link theorems really mention the model's arith / elidable",
           rc == 0 and all(seen.get(x) == "true" for x in arith), out[-500:])
    commit = [(t, c) for t, c in LINK_CLAIMS if c == "IrSemantics.callProc"]
    unlinked = [t for t, c in commit if seen.get((t, c)) != "true"]
    record("L2", "probe", "the `commit_rule_*` theorems (\"the model's commit rule equals the kernel's tx_result_state\") "
           "mention the model's callProc", rc == 0 and not unlinked,
           "statement and proof never reach IrSemantics.callProc: " + ", ".join(unlinked) if unlinked else out[-300:])


# ----------------------------------------------------------------------------- real raven-ir divergence probes

STRESS_ODIN = """package stress

Mode :: enum u8 { A, B, C }

S :: struct {
    a: u8,
    b: i8,
    m: Mode,
}

M1 :: -1
K3 :: 3

inner :: proc(s: ^S, d: i8) -> i8 {
    s.a = s.a + 1
    if d == 5 {
        return 5
    }
    s.b = s.b / d
    return s.b
}

two_returns :: proc(s: ^S, d: i8) -> i8 {
    if d > 0 {
        return inner(s, d)
    }
    s.a = 200
    return inner(s, d + 1)
}

discard :: proc(s: ^S, d: i8) {
    s.m = .C
    inner(s, d)
    r: i8 = inner(s, d)
    r = inner(s, r)
    s.b = r
}

const_div :: proc(x: i8) -> i8 {
    return x / M1 + x % M1
}

const_div3 :: proc(x: i8, y: u8) -> i8 {
    return x / K3 + x % K3 + i8(y / K3)
}

shifts :: proc(x: i8, y: u8, n: u16, w: u64) -> u8 {
    a: i8 = x << 7
    b: i8 = x >> 7
    c: u8 = y << w
    d: u8 = y >> n
    e: i8 = x << n
    return u8(a) + u8(b) + c + d + u8(e)
}

@(raven_checked)
neg :: proc(x: i8, y: u8) -> i8 {
    return -x + i8(-y)
}

sc2 :: proc(x: u8, d: u8, e: u8) -> bool {
    return (d != 0 && x / d > 1) || (e != 0 && x % e == 0) || x / e == 3
}

sw :: proc(s: ^S, x: u8) -> u8 {
    #partial switch s.m {
    case .A:
        s.a = s.a / x
        return 1
    case:
        if x > 3 {
            return 2
        }
    }
    switch x {
    case 1, 2:
        s.m = .B
    case 3:
        return 9
    case:
        s.a = 5
    }
    return s.a
}

mm :: proc(x: i8, y: i8, z: i8) -> i8 {
    return min(x, y) + max(y, z) + clamp(x, y, z)
}
"""

NS_ODIN = """package ns

S :: struct {
    a: u8,
}

bump :: proc(s: ^S, d: u8) -> u8 {
    s.a = s.a / d
    return s.a
}

// valid Odin: a parameter that happens to be spelled like the Lean namespace of the module
call :: proc(s: ^S, Ns: u8) {
    r: u8 = bump(s, Ns)
    s.a = r
}
"""


def def_body(text: str, name: str) -> str:
    m = re.search(rf"^def {name} .*?(?=^-- |^def |^end |\Z)", text, re.M | re.S)
    return m.group(0) if m else ""


def group_diverge() -> None:
    d = WORK / "diverge" / "stress"
    if d.exists():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    (d / "stress.odin").write_text(STRESS_ODIN)
    steps = [
        ("extract", [str(ROOT / "bin" / "raven-ir"), "extract-lean", "--module", "Stress", str(d / "stress.odin"), "-o", str(d / "Stress.lean")], None),
        ("build", ["lean", "-DwarningAsError=true", f"--root={d}", "-o", str(d / "Stress.olean"), str(d / "Stress.lean")], None),
        ("vectors", [str(ROOT / "bin" / "raven-ir"), "lean-vectors", "--module", "Stress", "--import", "Stress", "--seed", "7",
                     "--count", "200", str(d / "stress.odin"), "-o", str(d / "Vectors.lean")], None),
        ("check", ["lean", "-DwarningAsError=true", str(d / "Vectors.lean")], {"LEAN_PATH": str(d)}),
    ]
    failed = ""
    for step, argv, env in steps:
        rc, out = run(f"D1_stress_{step}", argv, env_extra=env)
        if rc != 0:
            failed = f"{step} exit {rc}: {out[-500:]}"
            break
    guards = len(re.findall(r"^#guard", (d / "Vectors.lean").read_text(), re.M)) if (d / "Vectors.lean").exists() else 0
    record("D1", "probe", "ir/eval.odin and the generated Lean agree on evaluator vectors for nested early returns in update "
           "calls, discarded results, constant divisors, cross-type shifts, checked negation, chained short circuits, "
           "switches and min/max/clamp", not failed and guards >= 1000, failed or f"{guards} guards",
           note=f"{guards} #guard vectors accepted by real Lean" if not failed else "")
    if (d / "Stress.lean").exists():
        text = (d / "Stress.lean").read_text()
        cd, cd3 = def_body(text, "const_div"), def_body(text, "const_div3")
        record("D2", "probe", "generated code keeps the guard for a constant divisor -1 and drops it for the constant 3",
               "raven_div_i8" in cd and "raven_rem_i8" in cd and "raven_div" not in cd3 and "raven_rem" not in cd3
               and "Int.tdiv" in cd3, (cd + cd3)[-500:])

    d = WORK / "diverge" / "ns"
    if d.exists():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    (d / "ns.odin").write_text(NS_ODIN)
    k_ok, k_detail = kill_fixture(ROOT, "D4")
    record("D4", "control", "the real worker keeps all four guards for `x / -1`, `x % -1`, `y << 9` (u8), `x >> 8` (i8) and its "
           "output agrees with evaluator vectors", k_ok and "4/4" in k_detail, k_detail)

    rc, out = run("D3_ns_extract",[str(ROOT / "bin" / "raven-ir"), "extract-lean", "--module", "Ns", str(d / "ns.odin"), "-o", str(d / "Ns.lean")])
    if rc != 0:
        record("D3", "probe", "a parameter named like the module's Lean namespace is extracted", False, out[-400:])
        return
    rc, out = run("D3_ns_build", ["lean", "-DwarningAsError=true", f"--root={d}", "-o", str(d / "Ns.olean"), str(d / "Ns.lean")])
    first = re.search(r"error.*", out)
    record("D3", "probe", "name freshness: valid Odin whose parameter is spelled like the module's Lean namespace (`Ns`) "
           "yields Lean that elaborates (qualified calls `Ns.bump` must not be captured by the local)",
           rc == 0, f"lean exit {rc}: {first.group(0)[:260] if first else out[-260:]}")


# ----------------------------------------------------------------------------- shadow checkouts

def make_shadow(name: str, mutations: dict[str, list[tuple[str, str]]], append: dict[str, str] | None = None) -> Path:
    """A copy of everything the gate reads, with `mutations` applied ({relative path: [(old, new)]})."""
    d = SHADOWS / name
    if d.exists():
        shutil.rmtree(d)
    (d / ".raven" / "self" / "olean" / "proofs" / "self").mkdir(parents=True)
    (d / ".shadow-config").mkdir()
    (d / "tests").mkdir()
    shutil.copytree(ROOT / "ir", d / "ir")
    shutil.copytree(ROOT / "proofs" / "self", d / "proofs" / "self")
    shutil.copytree(ROOT / "tests" / "self", d / "tests" / "self", ignore=shutil.ignore_patterns("__pycache__"))
    for link in ("bin", "examples", "lean-odin"):
        os.symlink(ROOT / link, d / link)
    os.symlink(ROOT / "tests" / "ir_corpus", d / "tests" / "ir_corpus")
    touched_ir = False
    for rel, edits in mutations.items():
        p = d / rel
        text = p.read_text()
        for old, new in edits:
            text = replace_once(text, old, new, rel)
        p.write_text(text)
        touched_ir = touched_ir or rel.startswith("ir/")
    for rel, extra in (append or {}).items():
        p = d / rel
        p.write_text(p.read_text() + extra)
    # kernel oleans from our own build, copied last so they are newer than the sources
    for m in ("IrKernelExtracted", "IrKernelProofs"):
        shutil.copy(OLEAN / "proofs" / "self" / f"{m}.olean", d / ".raven" / "self" / "olean" / "proofs" / "self" / f"{m}.olean")
    # an unmutated ir/ may reuse the worker: the CLI checks a content fingerprint of ir/ itself
    worker, stamp = ROOT / ".raven" / "raven-ir", ROOT / ".raven" / "raven-ir.stamp"
    if not touched_ir and worker.exists() and stamp.exists():
        shutil.copy2(worker, d / ".raven" / "raven-ir")
        shutil.copy2(stamp, d / ".raven" / "raven-ir.stamp")
    return d


def gate(shadow: Path, tag: str, relock: bool) -> dict:
    """Run the production content checks in a disposable copy with its own kernel imports.
    Never modify the real lock. For content probes, ignore the predictable digest
    mismatch so it cannot be counted as a successful detection.
    """
    rc, out = run(f"{tag}_gate", [sys.executable, str(Path(__file__).with_name("shadow_gate.py"))], cwd=shadow)
    ok = [m.split()[0] for m in re.findall(r"^\[ok\] (.*)$", out, re.M)]
    fail = [m.split()[0] for m in re.findall(r"^\[FAIL\] (.*)$", out, re.M)]
    if relock and fail == ["S6a"] and rc == 1:
        rc, fail = 0, []
    return {"rc": rc, "ok": ok, "fail": fail, "out": out}


def odin_test(shadow: Path, tag: str) -> tuple[bool, str]:
    rc, out = run(f"{tag}_odin_test_ir", ["odin", "test", "ir", ATTR, f"-out:{shadow / '.raven' / 'ir_test'}"], cwd=shadow)
    failed = sorted(set(re.findall(r"^ - ir\.(\w+)", out, re.M)))
    return rc == 0 and "All tests were successful" in out, ("exit %d; failing: %s" % (rc, ", ".join(failed[:6]) or "?"))


# Literal operands that the kernel predicate must NOT elide: a surviving elision mutant is shown
# to be a real miscompilation (not an equivalent mutant) when evaluator vectors reject its output.
KILL_ODIN = """package kill

M1 :: -1

divm :: proc(x: i8) -> i8 {
    return x / M1
}

remm :: proc(x: i8) -> i8 {
    return x % M1
}

shl9 :: proc(y: u8) -> u8 {
    return y << 9
}

shr8 :: proc(x: i8) -> i8 {
    return x >> 8
}
"""


def kill_fixture(root: Path, tag: str) -> tuple[bool, str]:
    """Extract KILL_ODIN with the worker of `root`, compile it and check evaluator vectors.
    Returns (pipeline accepted the output, detail)."""
    d = root / ".raven" / "adv_kill"
    if d.exists():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    (d / "kill.odin").write_text(KILL_ODIN)
    ir = str(root / "bin" / "raven-ir")
    steps = [
        ("extract", [ir, "extract-lean", "--module", "Kill", str(d / "kill.odin"), "-o", str(d / "Kill.lean")], None),
        ("build", ["lean", "-DwarningAsError=true", f"--root={d}", "-o", str(d / "Kill.olean"), str(d / "Kill.lean")], None),
        ("vectors", [ir, "lean-vectors", "--module", "Kill", "--import", "Kill", "--seed", "11", "--count", "64",
                     str(d / "kill.odin"), "-o", str(d / "Vectors.lean")], None),
        ("check", ["lean", "-DwarningAsError=true", str(d / "Vectors.lean")], {"LEAN_PATH": str(d)}),
    ]
    for step, argv, env in steps:
        rc, out = run(f"{tag}_kill_{step}", argv, cwd=root, env_extra=env)
        if rc != 0:
            first = re.search(r"error.*", out)
            return False, f"{step} exit {rc}: {first.group(0)[:200] if first else out[-200:]}"
    text = (d / "Kill.lean").read_text()
    guards = sum(text.count(h) for h in ("raven_div_i8 x", "raven_rem_i8 x", "raven_shl_u8 y", "raven_shr_i8 x"))
    return True, f"accepted; {guards}/4 guarded operations in the generated text"


SEM = "proofs/self/IrSemantics.lean"
LINK = "proofs/self/KernelLink.lean"
FRESH = "proofs/self/NameFreshness.lean"


def c_pristine() -> None:
    g = gate(make_shadow("c0_pristine", {}), "C0", relock=False)
    record("C0", "control", "the unmodified checkout passes the Track 2 gate (isolated semantic checks) in a shadow copy",
           g["rc"] == 0 and not g["fail"] and len(g["ok"]) >= 15, f"exit {g['rc']} failed={g['fail']} {g['out'][-400:]}")


def c_lock() -> None:
    sh = make_shadow("c1_comment_edit", {}, append={SEM: "\n-- reviewed\n"})
    g = gate(sh, "C1", relock=False)
    record("C1", "control", "a comment-only edit of IrSemantics.lean trips the staleness lock and nothing else",
           g["rc"] != 0 and g["fail"] == ["S6a"]
           and "changed since lock: proofs/self/IrSemantics.lean --" in g["out"], f"exit {g['rc']} failed={g['fail']}")


def c_model_bug() -> None:
    sh = make_shadow("c2_model_bug", {SEM: [("decide (n ≠ 0) && (!k.signed || decide (n ≠ -1))", "decide (n ≠ 0)")]})
    g = gate(sh, "C2", relock=True)
    record("C2", "control", "a real model bug (elision ignores the divisor -1) cannot be re-locked: the proofs stop compiling",
           g["rc"] != 0 and "S1" in g["fail"], f"exit {g['rc']} failed={g['fail']}")


def c_axiom() -> None:
    smuggled = ("ax" + "iom\n  adv_smuggled : False\n\ntheorem adv_uses_smuggled : (1 : Nat) = 2 := adv_smuggled.elim\n\nend IrSemantics")
    sh = make_shadow("c3_axiom_newline", {SEM: [("\nend IrSemantics", "\n" + smuggled)]})
    g = gate(sh, "C3", relock=True)
    record("C3", "control", "a custom axiom written so that the token scan misses it (keyword followed by a newline) is still "
           "rejected by the #print axioms audit", g["rc"] != 0 and "S1" in g["ok"] and "S2c" in g["fail"],
           f"exit {g['rc']} ok={g['ok'][:4]} failed={g['fail']}",
           note="the token scan S2b %s this axiom" % ("missed" if "S2b" in g["ok"] else "also caught"))


WEAKENED = {
    SEM: [
        # 1. contradictory hypothesis on the headline preservation theorem
        ("theorem callProc_optimize (body : Stmt) (args s : Nat → Int) :\n",
         "theorem callProc_optimize (body : Stmt) (args s : Nat → Int) (_h : False) :\n"),
        # 2. atomic rollback weakened to `x = x` (still mentions callProc and fault)
        ("    (h : (callProc body args s).2 = .fault f) : (callProc body args s).1 = s := by\n  unfold callProc at *\n  split at h <;> simp_all",
         "    (_h : (callProc body args s).2 = .fault f) : (callProc body args s).1 = (callProc body args s).1 := by\n  rfl"),
        # 3. a non-vacuity witness that witnesses nothing
        ("theorem witness_rollback (s : Nat → Int) :\n    callProc (.seq (.setSt 0 (.lit 5)) (.setSt 1 (.bin .div .i8 false true (.lit 1) (.lit 0)))) (fun _ => 0) s\n      = (s, .fault .divZero) := by\n  simp [callProc, exec, eval, arith]",
         "theorem witness_rollback (s : Nat → Int) : s = s := by\n  rfl"),
    ],
    LINK: [
        # 4. production link restricted to an empty set of operands
        ("theorem link_div_s (k : Kind) (c : Bool) (a b : Int64) (ha : RangeS (toK k) a) :\n",
         "theorem link_div_s (k : Kind) (c : Bool) (a b : Int64) (ha : RangeS (toK k) a) (_hv : a.toInt < a.toInt) :\n"),
    ],
    FRESH: [
        # 5. freshness only for a contradictory set of type names
        ("theorem proc_names_safe (types : List String) (svar : Req) (locals : List Req) :\n",
         "theorem proc_names_safe (types : List String) (svar : Req) (locals : List Req) (_h : types ≠ types) :\n"),
    ],
}

DRIFT = {
    SEM: [
        ("      | .ok y => .ok (min x y)", "      | .ok y => .ok (max x y)"),
        ("    exact ⟨min x y, by simp [eval, hx, hy]⟩", "    exact ⟨max x y, by simp [eval, hx, hy]⟩"),
        ("  | .cast k a =>\n    match eval fr a with\n    | .fault f => .fault f\n    | .ok x => .ok (k.wrap x)",
         "  | .cast _ a =>\n    match eval fr a with\n    | .fault f => .fault f\n    | .ok x => .ok x"),
        ("  | cast k a ih =>\n    intro fr h\n    obtain ⟨x, hx⟩ := ih fr h\n    exact ⟨k.wrap x, by simp [eval, hx]⟩",
         "  | cast _ a ih =>\n    intro fr h\n    obtain ⟨x, hx⟩ := ih fr h\n    exact ⟨x, by simp [eval, hx]⟩"),
    ],
}


def vacuity(cid: str, name: str, mutations: dict, want: str) -> None:
    g = gate(make_shadow(name, mutations), cid, relock=True)
    if "S1" not in g["ok"]:
        record(cid, "control", f"the mutant of {cid} is well formed (Lean still compiles it, so only a vacuity gate can object)",
               False, f"exit {g['rc']} failed={g['fail']} {g['out'][-500:]}")
        return
    caught = [f for f in g["fail"] if f.startswith(("S2", "S3", "S4", "S5"))]
    record(cid, "probe", want, g["rc"] != 0 and bool(caught),
           f"all proofs compile, every content gate passes ({len(g['ok'])} [ok], 0 [FAIL]) for the "
           f"mutated sources (exit {g['rc']})" if g["rc"] == 0 else f"exit {g['rc']} failed={g['fail']}",
           note=("caught by " + ", ".join(caught)) if caught else "")


SOURCE_MUTANTS = [
    ("P0", "names_loop_disabled", "gate", "emit_proc stops searching for a fresh name (the fixed shadowing bug is back)",
     {"ir/emit_lean.odin": [("    for n := id; name != \"\" && (name in used^); n += 1 {", "    for n := id; n == id && (name in used^); n += 1 {")]}),
    ("P1", "emit_div_elision_any_literal", "probe", "ir/emit_lean.odin drops the `/ %` guard for every literal divisor (ignores the kernel predicate, so `x / -1` loses its MIN guard)",
     {"ir/emit_lean.odin": [("        if !kernel_can_elide_div(k, is_lit, lit) {", "        if !is_lit {")]}),
    ("P2", "bridge_div_elision_unsigned_rule", "probe", "ir/kernel_bridge.odin asks the unsigned predicate for signed kinds (`x / -1` elided although the kernel proof forbids it)",
     {"ir/kernel_bridge.odin": [("        return kernel.can_elide_div_guard_s(kernel_kind(k), is_lit, i64(lit))", "        return kernel.can_elide_div_guard_u(is_lit, u64(lit))")]}),
    ("P3", "eval_commit_always", "probe", "ir/eval.odin call_proc commits the working state even after a fault (no rollback)",
     {"ir/eval.odin": [("        if tx_decide(f.kind).commit {", "        if tx_decide(f.kind).commit || true {")]}),
    ("P4", "returns_if_or", "control","ir/emit_lean.odin stmt_returns treats `if` as returning when one branch returns (live code pruned)",
     {"ir/emit_lean.odin": [("        return list_returns(q, n.then_body) && list_returns(q, n.else_body)", "        return list_returns(q, n.then_body) || list_returns(q, n.else_body)")]}),
    ("P5", "emit_shift_elision_any_literal", "probe", "ir/emit_lean.odin drops the shift guard for every literal count (ignores the kernel predicate)",
     {"ir/emit_lean.odin": [("        if c, ok := literal_int(n.right); kernel_can_elide_shift(k, ok, c) {", "        if c, ok := literal_int(n.right); ok {")]}),
    ("P6", "eval_and_no_short_circuit", "probe", "ir/eval.odin evaluates the right operand of `&&` even when the left is false",
     {"ir/eval.odin": [("    if n.op == .And && l.i == 0 {", "    if n.op == .And && l.i == 0 && false {")]}),
]


def source_mutant(cid: str, name: str, kind: str, what: str, mutations: dict) -> None:
    sh = make_shadow(f"{cid.lower()}_{name}", mutations)
    g = gate(sh, cid, relock=True)
    built = (sh / ".raven" / "raven-ir").exists()
    content = [f for f in g["fail"] if not f.startswith("S6")]
    t_ok, t_detail = odin_test(sh, cid)
    by_gate, by_tests = g["rc"] != 0 and bool(content), not t_ok and " - ir." in (LOGS / f"{cid}_odin_test_ir.log").read_text()
    where = []
    if by_gate:
        where.append("Track 2 gate (" + ", ".join(content) + ")")
    if by_tests:
        where.append("odin test ir (" + t_detail + ")")
    if not built:
        record(cid, "control", f"mutant worker for {cid} was built from the mutated sources", False, g["out"][-500:])
        return
    want = f"production mutant must be rejected: {what}"
    if kind == "control":
        record(cid, "control", want + " -- by the Track 2 gate", by_gate, f"gate exit {g['rc']} failed={g['fail']}",
               note="caught by " + "; ".join(where) if where else "")
        return
    if kind == "gate":
        # Track 2 has a gate whose stated purpose is exactly this property (S5: name freshness on
        # generated output), so being caught by the Odin unit tests alone is not enough.
        record(cid, "probe", want + " -- by the Track 2 name-freshness gate S5, which claims to check it on generated output",
               by_gate, f"Track 2 gate exit {g['rc']} with {len(g['ok'])} [ok], S5a-S5d pass and the sources are re-locked: "
               "the S5 fixture never makes the allocator loop run (its locals become x_3, x_4, x_2_5, no second collision)",
               note="caught by " + "; ".join(where) if where else "")
        return
    record(cid, "probe", want, by_gate or by_tests,
           f"survives: Track 2 gate exit {g['rc']} with {len(g['ok'])} [ok] without counting digest changes; odin test ir passes",
           note=("caught by " + "; ".join(where) + ("" if by_gate else " -- the Track 2 agreement gates (S4/S5) did NOT notice")) if where else "")
    if not (by_gate or by_tests):
        accepted, detail = kill_fixture(sh, cid)
        record(cid + "k", "control", f"the surviving mutant {cid} is a real miscompilation, not an equivalent mutant: evaluator "
               "vectors on literal `/ -1`, `% -1`, `<< 9`, `>> 8` reject the mutant worker's Lean", not accepted, detail,
               note=detail if not accepted else "")


# ----------------------------------------------------------------------------- main

def tasks() -> list[tuple[str, str, callable]]:
    t: list[tuple[str, str, callable]] = [
        ("lean", "lean", group_lean),
        ("diverge", "diverge", group_diverge),
        ("C0", "controls", c_pristine), ("C1", "controls", c_lock), ("C2", "controls", c_model_bug), ("C3", "controls", c_axiom),
        ("V1", "vacuity", lambda: vacuity("V1", "v1_weakened_theorems", WEAKENED,
            "weakened theorems are rejected by the non-vacuity gates: `callProc_optimize` under a `False` hypothesis, "
            "`callProc_fault_rolls_back` concluding `x = x`, `witness_rollback` proving `s = s`, `link_div_s` for an empty "
            "operand set, `proc_names_safe` under `types ≠ types`")),
        ("V2", "vacuity", lambda: vacuity("V2", "v2_model_drift", DRIFT,
            "a model whose `min` computes `max` and whose integer conversion no longer wraps (both contradict ir/eval.odin) "
            "is rejected by a proof, a link theorem or the agreement gate")),
    ]
    for cid, name, kind, what, mutations in SOURCE_MUTANTS:
        t.append((cid, "source", lambda cid=cid, name=name, kind=kind, what=what, mutations=mutations:
                  source_mutant(cid, name, kind, what, mutations)))
    return t


def store() -> None:
    RESULTS.mkdir(parents=True, exist_ok=True)
    for c in CHECKS:
        (RESULTS / f"{c['id']}.json").write_text(json.dumps(c, indent=1))
    prev = []
    ev = WORK / "evidence.json"
    if ev.exists():
        prev = json.loads(ev.read_text()).get("commands", [])
    names = {c["step"] for c in COMMANDS}
    merged = [c for c in prev if c["step"] not in names] + COMMANDS
    ev.write_text(json.dumps({"commands": merged}, indent=1))


def report() -> int:
    checks = [json.loads(p.read_text()) for p in sorted(RESULTS.glob("*.json"))] if RESULTS.exists() else []
    broken = [c for c in checks if not c["ok"] and c["kind"] == "control"]
    findings = [c for c in checks if not c["ok"] and c["kind"] == "probe"]
    held = [c for c in checks if c["ok"]]
    print(f"\n{len(checks)} checks: {len(held)} hold, {len(findings)} finding(s), {len(broken)} broken control(s); "
          f"logs in {LOGS.relative_to(ROOT)}", flush=True)
    for c in findings:
        print(f"  FINDING {c['id']}: {c['want']}\n          observed: {c['detail']}", flush=True)
    for c in broken:
        print(f"  BROKEN  {c['id']}: {c['want']}\n          observed: {c['detail']}", flush=True)
    code = 2 if broken else (1 if findings else 0)
    lines = [f"$ {' '.join(sys.argv)}", f"exit {code}", ""]
    for c in checks:
        status = "ok" if c["ok"] else ("FINDING" if c["kind"] == "probe" else "BROKEN")
        lines.append(f"[{status}] {c['id']} ({c['kind']}) {c['want']}")
        if c["detail"] and not c["ok"]:
            lines.append(f"    observed: {c['detail']}")
        if c["note"]:
            lines.append(f"    note: {c['note']}")
    (WORK / "summary.log").write_text("\n".join(lines) + "\n")
    return code


def main() -> int:
    args = sys.argv[1:]
    if "--report" in args:
        return report()
    all_tasks = tasks()
    if "--list" in args:
        for tid, group, _ in all_tasks:
            print(f"{group:9} {tid}")
        return 0
    only = set(args[args.index("--only") + 1].split(",")) if "--only" in args else None
    jobs = int(args[args.index("--jobs") + 1]) if "--jobs" in args else 4
    chosen = [t for t in all_tasks if only is None or t[0] in only or t[1] in only]
    WORK.mkdir(parents=True, exist_ok=True)
    rc, out = run("version_lean", ["lean", "--version"])
    record("T0", "control", "Lean 4.36 toolchain", rc == 0 and "4.36" in out, out[-200:])
    needs_olean = any(t[1] != "diverge" for t in chosen)
    if needs_olean and not any(t[0] == "lean" for t in chosen) and not build_proofs():
        store()
        return report()
    serial = [t for t in chosen if t[1] in ("lean", "diverge")]
    shadowed = [t for t in chosen if t[1] not in ("lean", "diverge")]

    def guarded(task) -> None:
        tid, _, fn = task
        try:
            fn()
        except Exception as exc:  # a harness error is a broken control, never a silent pass
            record(tid, "control", "harness step completes", False, f"{type(exc).__name__}: {exc}")

    for t in serial:
        guarded(t)
    if shadowed and (OLEAN / "stamp.json").exists():
        with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as pool:
            list(pool.map(guarded, shadowed))
    store()
    return report()


if __name__ == "__main__":
    sys.exit(main())
