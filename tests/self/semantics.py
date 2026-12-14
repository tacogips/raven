"""Track 2 of the self-verification: IR semantics, preservation, freshness and production linkage.

Called by tests/self/run.py (`check(H, fast)`, H is the run.py module namespace so that the
evidence list, logging and Lean helpers are shared).  Everything is a subprocess with an argument
array; the real `lean`, `odin` and `bin/raven-ir` are used.

Gates
  S1  Lean builds IrSemantics, NameFreshness and KernelLink with -DwarningAsError=true.
  S2  `#print axioms` for every theorem: only propext / Classical.choice / Quot.sound; the proof
      sources contain no shortcut token; the expected theorems exist (no theorem silently removed).
  S3  non-vacuity: witness theorems exist, no theorem concludes `True`, and statements that must
      mention faults / state / guards do (a theorem weakened to a tautology is caught).
  S4  agreement with ACTUAL generated output: Odin fixtures are extracted by `raven-ir
      extract-lean`, compiled by Lean, and a Lean file that imports the model checks (#guard)
      that the model's `callProc` (and its `optimize`d form) equals the generated function on a
      grid of boundary inputs, including faults and the atomic rollback of nested update calls;
      a deliberately wrong model must be rejected; the generated text must show guard elision and
      dead-code removal exactly where the model says so.
  S5  name freshness on generated output: every binder of every generated definition is distinct
      and none is a type name.
  S6  staleness lock: the Odin sources the model mirrors and the proof sources are hashed in
      proofs/self/semantics.lock.json; any change fails until re-reviewed and `--update-lock`ed;
      the raven-ir worker must be at least as new as ir/*.odin.
  S7  proof mutants: seeded bugs in the model must break the proofs (so a proof cannot pass
      vacuously).
"""

import concurrent.futures
import hashlib
import json
import re
import shutil
import sys
from pathlib import Path

MODULES = ["IrSemantics", "NameFreshness", "KernelLink"]
LOCK = "proofs/self/semantics.lock.json"
LOCKED = [
    "proofs/self/statements.pins.json", "tests/self/Contracts.lean",
    "ir/kernel/kernel.odin", "ir/kernel_bridge.odin", "ir/eval.odin", "ir/types.odin",
    "ir/lower.odin", "ir/emit_lean.odin", "ir/emit_quint.odin",
    "proofs/self/IrKernelExtracted.lean", "proofs/self/IrKernelProofs.lean",
    "proofs/self/IrSemantics.lean", "proofs/self/NameFreshness.lean", "proofs/self/KernelLink.lean",
]

REQUIRED = {
    "IrSemantics": [
        "wrap_in_range", "wrap_idem", "arith_in_range", "eval_bin_in_range", "band_short_circuit",
        "bor_short_circuit", "band_guards_fault", "band_reaches_fault", "callProc_fault_rolls_back",
        "callProc_commits", "exec_fault_absorbs", "exec_return_absorbs", "callUpd_fault_propagates",
        "write_then_fault_is_invisible", "callProcOpt_none_iff", "arith_elide", "elide_preserves",
        "returns_sound", "prune_preserves", "prune_removes_dead_tail", "arith_total", "expr_nofault",
        "stmt_nofault", "callProc_nofault", "elide_mayFault_mono", "elideStmt_preserves",
        "optimize_preserves", "callProc_optimize", "witness_div_zero", "witness_div_overflow",
        "witness_shift_range", "witness_checked_overflow", "witness_wrap", "witness_elision",
        "witness_rollback", "witness_commit",
    ],
    "NameFreshness": [
        "decimal_injective", "local_injective", "state_injective",
        "search_sound", "search_cand", "search_complete", "allocAll_length", "allocAll_fresh",
        "proc_names_safe", "proc_names_total", "collision_is_resolved", "double_collision_is_resolved",
    ],
    "KernelLink": [
        "link_add_s", "link_sub_s", "link_mul_s", "link_add_u", "link_sub_u", "link_mul_u",
        "link_div_s", "link_rem_s", "link_div_u", "link_rem_u", "link_shl_s", "link_shr_s",
        "link_shl_u", "link_shr_u", "elide_div_s_agrees", "elide_div_u_agrees",
        "elide_shift_s_agrees", "elide_shift_u_agrees", "commit_rule_fault", "commit_rule_return",
        "commit_rule_fallthrough", "shr_in_range",
    ],
}

# Statements that must keep mentioning these tokens (a theorem weakened to something trivial
# stops mentioning them).
MUST_MENTION = {
    "elide_preserves": ["eval", "elide"],
    "prune_preserves": ["exec", "prune"],
    "optimize_preserves": ["exec", "optimize"],
    "callProc_optimize": ["callProc", "optimize"],
    "callProc_fault_rolls_back": ["callProc", "fault"],
    "stmt_nofault": ["stmtMayFault", "fault"],
    "link_div_s": ["eval_div_s", "arith"],
    "link_shl_u": ["eval_shl_u", "arith"],
    "link_mul_s": ["eval_mul_s", "arith"],
    "elide_div_s_agrees": ["can_elide_div_guard_s", "elidable"],
    "commit_rule_fault": ["tx_result_state", "toFK", "callProc", "exec"],
    "commit_rule_return": ["tx_result_state", "callProc", "exec"],
    "commit_rule_fallthrough": ["tx_result_state", "callProc", "exec"],
    "allocAll_fresh": ["Nodup", "allocAll"],
}


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def theorem_table(path: Path) -> dict[str, str]:
    """Qualified theorem name -> its statement text (up to `:=`)."""
    text = path.read_text()
    ns = re.search(r"^namespace\s+(\S+)", text, re.M)
    prefix = ns.group(1) + "." if ns else ""
    out = {}
    for m in re.finditer(r"^theorem\s+([A-Za-z0-9_'.]+)(.*?):=", text, re.M | re.S):
        out[prefix + m.group(1)] = m.group(2)
    return out


def lean_src(H, name: str) -> Path:
    return H.ROOT / "proofs" / "self" / f"{name}.lean"


def build_chain(H, names: list[str], root: Path, olean: Path, search: str, tag: str) -> tuple[bool, str]:
    (olean / "proofs" / "self").mkdir(parents=True, exist_ok=True)
    for n in names:
        src = root / "proofs" / "self" / f"{n}.lean"
        rc, out = H.run(f"{tag}_build_{n}", ["lean", "-DwarningAsError=true", f"--root={root}", "-o",
                        str(olean / "proofs" / "self" / f"{n}.olean"), str(src)],
                        env_extra={"LEAN_PATH": search}, timeout=3000)
        if rc != 0:
            return False, f"{n}: {out}"
    return True, ""


# ------------------------------------------------------------------------- mutants

MUTANTS = [
    ("s1_elide_ignores_minus_one", "IrSemantics",
     "decide (n ≠ 0) && (!k.signed || decide (n ≠ -1))", "decide (n ≠ 0)"),
    ("s2_prune_drops_live_tail", "IrSemantics",
     "| .seq a b => if returns a then prune a else .seq (prune a) (prune b)", "| .seq a b => prune a"),
    ("s3_returns_ite_or", "IrSemantics",
     "| .ite _ t e => returns t && returns e", "| .ite _ t e => returns t || returns e"),
    ("s4_shl_guard_off_by_one", "IrSemantics",
     "(if 0 ≤ b ∧ b < k.bits then .ok (k.wrap (a * 2 ^ b.toNat)) else .fault .shiftRange)",
     "(if 0 ≤ b ∧ b ≤ k.bits then .ok (k.wrap (a * 2 ^ b.toNat)) else .fault .shiftRange)"),
    ("s5_mayfault_ignores_checked", "IrSemantics",
     "| .bin op _ c g a b => opFaults op c g || exprMayFault a || exprMayFault b",
     "| .bin op _ c g a b => exprMayFault a || exprMayFault b"),
    ("s6_fault_exposes_working_state", "IrSemantics",
     "| .fault f => (s, .fault f)", "| .fault f => (fun _ => 0, .fault f)"),
    ("s7_sub_is_add", "IrSemantics",
     "| .sub => ovf k checked (a - b)", "| .sub => ovf k checked (a + b)"),
    ("s9_reused_suffix", "NameFreshness", "(first + i).repr", "(first + i % 2).repr"),
    ("s8_search_ignores_used", "NameFreshness",
     "if c i ∈ used then search used c fuel (i + 1)", "if c i ∈ ([] : List String) then search used c fuel (i + 1)"),
]


def run_mutant(H, mut) -> tuple[str, bool, str]:
    name, module, old, new = mut
    src = lean_src(H, module).read_text()
    if src.count(old) != 1:
        return name, False, f"mutation anchor occurs {src.count(old)} times"
    d = H.WORK / "semmut" / name
    if d.exists():
        shutil.rmtree(d)
    (d / "proofs" / "self").mkdir(parents=True)
    for n in MODULES:
        shutil.copy(lean_src(H, n), d / "proofs" / "self" / f"{n}.lean")
    (d / "proofs" / "self" / f"{module}.lean").write_text(src.replace(old, new))
    # a mutated model must also break the kernel link, so KernelLink is rebuilt on top of it
    order = ["IrSemantics", "KernelLink"] if module == "IrSemantics" else [module]
    # Lean resolves the whole proofs namespace in the first search root.
    # Put the unchanged kernel imports there too, so a missing dependency
    # cannot be mistaken for evidence that a semantic mutation was detected.
    local = d / "olean" / "proofs" / "self"
    local.mkdir(parents=True)
    for dep in ("IrKernelExtracted.olean", "IrKernelProofs.olean"):
        shutil.copy(H.OLEAN / "proofs" / "self" / dep, local / dep)
    ok, detail = build_chain(H, order, d, d / "olean", str(d / "olean"), f"semmut_{name}")
    if ok:
        return name, False, "unchanged proofs still compile"
    # Require an actual proof failure, excluding missing imports and lint errors.
    for mod, line, msg in re.findall(r"(\w+)\.lean:(\d+):\d+: error: ([^\n]+)", detail):
        if mod not in order or not msg.startswith(("omega could not prove", "Tactic ", "Type mismatch", "unsolved goals", "Invalid projection", "Application type mismatch")):
            continue
        lines = (d / "proofs" / "self" / f"{mod}.lean").read_text().splitlines()
        for decl in reversed(lines[:int(line)]):
            if re.match(r"^(?:def|structure|inductive|namespace|end)\b", decl):
                break
            thm = re.match(r"^theorem\s+(\S+)", decl)
            if thm:
                return name, True, f"{mod}.{thm[1]} at line {line}"
    return name, False, f"no proof failure found: {detail[:360]}"


# ------------------------------------------------------------------------- generated-output agreement

AGREE_ODIN = """package gen

S :: struct {
    a: u8,
    b: i8,
}

inner :: proc(s: ^S, d: i8) -> i8 {
    s.a = s.a + 1
    s.b = s.b / d
    return s.b
}

outer :: proc(s: ^S, d: i8) {
    s.a = 7
    r: i8 = inner(s, d)
    s.b = r
}

early :: proc(s: ^S, x: u8) -> u8 {
    s.a = s.a + x
    if x == 0 {
        return 7
    }
    s.b = s.b / 2
    if x > 100 {
        return s.a
    } else {
        return 3
    }
    s.a = 99
    return 5
}

sc :: proc(x: u8, d: u8) -> bool {
    return d != 0 && x / d > 1
}

@(raven_checked)
addc :: proc(x: u8, y: u8) -> u8 {
    return x + y
}

shl :: proc(x: u8, n: u8) -> u8 {
    return x << n
}

min_div :: proc(x: i8) -> i8 {
    return x / -1
}

wide_shift :: proc(x: u8) -> u8 {
    return x << 8
}

divrem :: proc(x: i8, d: i8) -> i8 {
    return x / d + x % d
}
"""

# Hand transcription of each procedure into the model (the trusted step of this gate: it is
# reviewed once, the agreement with generated output then checks it on every run).
AGREE_MODELS = """
def innerM : Stmt :=
  .seq (.setSt 0 (.bin .add .u8 false false (.st 0) (.lit 1)))
    (.seq (.setSt 1 (.bin .div .i8 false true (.st 1) (.loc 0))) (.ret (.st 1)))

def outerM : Stmt :=
  .seq (.setSt 0 (.lit 7)) (.seq (.callUpd innerM (.loc 0) 1) (.setSt 1 (.loc 1)))

def earlyM : Stmt :=
  .seq (.setSt 0 (.bin .add .u8 false false (.st 0) (.loc 0)))
  (.seq (.ite (.bin .eq .u8 false false (.loc 0) (.lit 0)) (.ret (.lit 7)) .skip)
  (.seq (.setSt 1 (.bin .div .i8 false true (.st 1) (.lit 2)))
  (.seq (.ite (.bin .lt .u8 false false (.lit 100) (.loc 0)) (.ret (.st 0)) (.ret (.lit 3)))
        (.seq (.setSt 0 (.lit 99)) (.ret (.lit 5))))))

def scM : Stmt :=
  .ret (.bin .band .u8 false false (.bin .lt .u8 false false (.lit 0) (.loc 1))
    (.bin .lt .u8 false false (.lit 1) (.bin .div .u8 false true (.loc 0) (.loc 1))))

def addcM : Stmt := .ret (.bin .add .u8 true false (.loc 0) (.loc 1))
def shlM : Stmt := .ret (.bin .shl .u8 false true (.loc 0) (.loc 1))
def divremM : Stmt :=
  .ret (.bin .add .i8 false false (.bin .div .i8 false true (.loc 0) (.loc 1))
    (.bin .rem .i8 false true (.loc 0) (.loc 1)))
"""

AGREE_HELPERS = """
import proofs.self.IrSemantics
import Gen
open IrSemantics

def zero : Nat → Int := fun _ => 0
def stA (a b : Int) : Nat → Int := fun i => if i = 0 then a else if i = 1 then b else 0
def mkS (a b : Int) : Gen.S := ⟨UInt8.ofNat a.toNat, Int8.ofInt b⟩
def cs (s : Gen.S) : Nat → Int := fun i => if i = 0 then s.a.toNat else if i = 1 then s.b.toInt else 0
def args1 (x : Int) : Nat → Int := fun i => if i = 0 then x else 0
def args2 (x y : Int) : Nat → Int := fun i => if i = 0 then x else if i = 1 then y else 0
def ag (m g : Option ((Nat → Int) × Int)) : Bool :=
  match m, g with
  | none, none => true
  | some (s1, v1), some (s2, v2) => s1 0 == s2 0 && s1 1 == s2 1 && v1 == v2
  | _, _ => false

def U8 : List Int := [0, 1, 2, 3, 100, 101, 127, 128, 200, 254, 255]
def I8 : List Int := [-128, -127, -64, -2, -1, 0, 1, 2, 63, 127]
def SH : List Int := [0, 1, 3, 7, 8, 9, 200, 255]
"""

# (label, guard expression).  `M` is replaced by the model body and the same check is run for
# `optimize M`, so both the raw model and the transformed one are compared with generated code.
AGREE_CASES = [
    ("inner", "U8.all fun a => I8.all fun b => I8.all fun d => "
              "AG (callProcOpt M (args1 d) (stA a b)) "
              "((Gen.inner (mkS a b) (Int8.ofInt d)).map fun r => (cs r.1, r.2.toInt))", "innerM"),
    ("outer (nested update call, rollback)", "U8.all fun a => I8.all fun b => I8.all fun d => "
              "AG (callProcOpt M (args1 d) (stA a b)) "
              "((Gen.outer (mkS a b) (Int8.ofInt d)).map fun r => (cs r, 0))", "outerM"),
    ("early (elision + dead tail)", "U8.all fun a => I8.all fun b => U8.all fun x => "
              "AG (callProcOpt M (args1 x) (stA a b)) "
              "(let r := Gen.early (mkS a b) (UInt8.ofNat x.toNat); some (cs r.1, r.2.toNat))", "earlyM"),
    ("sc (short circuit)", "U8.all fun x => U8.all fun d => "
              "AG (callProcOpt M (args2 x d) zero) "
              "((Gen.sc (UInt8.ofNat x.toNat) (UInt8.ofNat d.toNat)).map fun v => (zero, if v then 1 else 0))", "scM"),
    ("addc (checked overflow)", "U8.all fun x => U8.all fun y => "
              "AG (callProcOpt M (args2 x y) zero) "
              "((Gen.addc (UInt8.ofNat x.toNat) (UInt8.ofNat y.toNat)).map fun v => (zero, v.toNat))", "addcM"),
    ("shl (shift guard)", "U8.all fun x => SH.all fun n => "
              "AG (callProcOpt M (args2 x n) zero) "
              "((Gen.shl (UInt8.ofNat x.toNat) (UInt8.ofNat n.toNat)).map fun v => (zero, v.toNat))", "shlM"),
    ("divrem (div/rem guards)", "I8.all fun x => I8.all fun d => "
              "AG (callProcOpt M (args2 x d) zero) "
              "((Gen.divrem (Int8.ofInt x) (Int8.ofInt d)).map fun v => (zero, v.toInt))", "divremM"),
]

AGREE_STATIC = """
#guard Gen.min_div (-128) == none
#guard Gen.min_div 3 == some (-3)
#guard Gen.wide_shift 1 == none
-- the static analyses agree with what the emitter did (see the text checks in the Python gate)
#guard exprMayFault (elide (.bin .div .i8 false true (.st 1) (.lit 2))) == false
#guard exprMayFault (elide (.bin .div .i8 false true (.st 1) (.loc 0))) == true
#guard exprMayFault (elide (.bin .div .i8 false true (.st 1) (.lit (-1)))) == true
#guard exprMayFault (elide (.bin .shl .u8 false true (.loc 0) (.lit 8))) == true
#guard exprMayFault (elide (.bin .shl .u8 false true (.loc 0) (.lit 7))) == false
#guard returns (.ite (.lit 1) (.ret (.lit 1)) (.ret (.lit 2))) == true
#guard returns (.ite (.lit 1) (.ret (.lit 1)) .skip) == false
"""


def agreement_lean(wrong: bool) -> str:
    parts = [AGREE_HELPERS, AGREE_MODELS]
    if wrong:
        # a deliberately wrong transcription: the dead tail is not dead (it returns first).
        parts[1] = AGREE_MODELS.replace("(.ite (.bin .lt .u8 false false (.lit 100) (.loc 0)) (.ret (.st 0)) (.ret (.lit 3)))",
                                        "(.ite (.bin .lt .u8 false false (.lit 100) (.loc 0)) (.ret (.st 0)) (.ret (.lit 4)))")
        assert parts[1] != AGREE_MODELS
    for label, guard, model in AGREE_CASES:
        parts.append(f"-- {label}")
        for variant in (model, f"(optimize {model})"):
            expr = guard.replace("AG (callProcOpt M", f"ag (callProcOpt {variant}").replace("AG ", "ag ")
            # the second (generated) argument of `ag` is the remainder of the guard
            parts.append(f"#guard {expr}")
    parts.append(AGREE_STATIC)
    return "\n".join(parts) + "\n"


def check_agreement(H) -> None:
    d = H.WORK / "agree"
    if d.exists():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    odin = d / "gen.odin"
    odin.write_text(AGREE_ODIN)
    gen = d / "Gen.lean"
    rc, out = H.run("agree_extract", [H.RAVEN_IR, "extract-lean", "--module", "Gen", str(odin), "-o", str(gen)])
    H.expect("S4a raven-ir extracts the agreement fixtures", rc == 0, out[-400:])
    if rc != 0:
        return
    rc, out = H.run("agree_gen_build", ["lean", "-DwarningAsError=true", f"--root={d}", "-o", str(d / "Gen.olean"), str(gen)])
    H.expect("S4b generated Lean compiles with -DwarningAsError=true", rc == 0, out[-400:])
    if rc != 0:
        return
    text = gen.read_text()

    def body(name: str) -> str:
        m = re.search(rf"^def {name} .*?(?=^-- proof obligation|^def |\Z)", text, re.M | re.S)
        return m.group(0) if m else ""

    early, inner = body("early"), body("inner")
    H.expect("S4c generated `early`: literal divisor `/ 2` has no guard (model: elide)",
             bool(early) and "raven_div_i8" not in early and "Int.tdiv s.b.toInt 2" in early, early[-300:])
    H.expect("S4d generated `early`: statements after the exhaustive return are gone (model: prune)",
             bool(early) and "(99" not in early and "(5 : UInt8)" not in early and "Id.run" in early, early[-300:])
    H.expect("S4e generated `inner`: variable divisor keeps its guard", "raven_div_i8 s.b d" in inner, inner[-300:])
    H.expect("S4f generated `outer`: a callee fault propagates as `Option` (`← _root_.Gen.inner`)",
             "← (_root_.Gen.inner s d)" in body("outer"), body("outer")[-300:])

    agree = d / "Agree.lean"
    agree.write_text(agreement_lean(False))
    n_guards = len(re.findall(r"^#guard", agree.read_text(), re.M))
    rc, out = H.run("agree_check", ["lean", "-DwarningAsError=true", str(agree)],
                    env_extra={"LEAN_PATH": H.lean_path(d, H.OLEAN)})
    H.expect(f"S4g model == generated output (and optimized model == generated) on {n_guards} #guard grids",
             rc == 0 and n_guards >= 16, out[-800:])
    wrong = d / "AgreeWrong.lean"
    wrong.write_text(agreement_lean(True))
    rc, out = H.run("agree_wrong", ["lean", "-DwarningAsError=true", str(wrong)],
                    env_extra={"LEAN_PATH": H.lean_path(d, H.OLEAN)})
    H.expect("S4h a wrong model transcription is rejected (the agreement check can fail)",
             rc != 0 and "did not evaluate to `true`" in out and "AgreeWrong.lean:" in out, out[-300:])


NAMES_ODIN = """package names

Mode :: enum u8 { A, B }
Mode_state :: enum u8 { Off, On }

S :: struct {
    m: Mode,
    extra: Mode_state,
}

f :: proc(x: u8, x_3: u8, x_4: u8) -> u8 {
    {
        x: u8 = 1
        {
            x: u8 = 2
            x_2: u8 = 3
            return x + x_2 + x_3 + x_4
        }
    }
}

g :: proc(Mode: ^S) {
    Mode.m = .B
}
"""


def check_names(H) -> None:
    d = H.WORK / "names"
    if d.exists():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    odin = d / "names.odin"
    odin.write_text(NAMES_ODIN)
    ext = d / "Names.lean"
    rc, out = H.run("names_extract", [H.RAVEN_IR, "extract-lean", "--module", "Names", str(odin), "-o", str(ext)])
    H.expect("S5a name-collision fixture extracts", rc == 0, out[-300:])
    if rc != 0:
        return
    rc, out = H.run("names_build", ["lean", "-DwarningAsError=true", f"--root={d}", "-o", str(d / "Names.olean"), str(ext)])
    H.expect("S5b name-collision fixture compiles with -DwarningAsError=true", rc == 0, out[-400:])
    text = ext.read_text()
    types = {"Mode", "Mode_state", "S", "Names"}
    bad = []
    seen_defs = set()
    for m in re.finditer(r"^def (\w+) ((?:\([^)]*\) )*):.*?(?=^-- proof obligation|^def |\Z)", text, re.M | re.S):
        if m.group(1).endswith("_no_fault"):
            continue
        seen_defs.add(m.group(1))
        # `let mut s := s` re-binds the state parameter to itself (same variable, not a new local)
        lets = [n for n in re.findall(r"let mut (\w+)", m.group(0))
                if not re.search(rf"let mut {n} := {n}\s*$", m.group(0), re.M)]
        binders = re.findall(r"\((\w+) :", m.group(2)) + lets
        expected = {"f": ["x", "x_3", "x_4", "x_5", "x_6", "x_2"], "g": ["Mode_state_2"]}
        if m.group(1) in expected and binders != expected[m.group(1)]:
            bad.append(f"{m.group(1)}: unexpected collision sequence {binders}")
        if len(binders) != len(set(binders)):
            bad.append(f"{m.group(1)}: duplicate binder in {binders}")
        if types & set(binders):
            bad.append(f"{m.group(1)}: binder named like a type in {binders}")
    H.expect(f"S5c every binder of {len(seen_defs)} generated defs is distinct and not a type name (NameFreshness model)",
             seen_defs == {"f", "g"} and not bad, "; ".join(bad))
    rc, out = H.run("names_vectors_gen", [H.RAVEN_IR, "lean-vectors", "--module", "Names", "--import", "Names", "--seed", "5",
                                          "--count", "24", str(odin), "-o", str(d / "Vectors.lean")])
    rc2, out2 = H.run("names_vectors_check", ["lean", "-DwarningAsError=true", str(d / "Vectors.lean")],
                      env_extra={"LEAN_PATH": str(d)}) if rc == 0 else (1, out)
    H.expect("S5d vectors from the evaluator agree with the generated names fixture", rc == 0 and rc2 == 0, (out + out2)[-300:])


# ------------------------------------------------------------------------- lock / staleness

def lock_state(H) -> dict[str, str]:
    return {p: sha(H.ROOT / p) for p in LOCKED}


def check_lock(H, update: bool) -> None:
    lock_path = H.ROOT / LOCK
    now = lock_state(H)
    if update:
        if H.FAILURES:
            print(f"[FAIL] S6 refusing to write {LOCK} while other checks fail")
            H.FAILURES.append("S6 lock not written")
            return
        lock_path.write_text(json.dumps({"note": "sha256 of every Odin source the semantic model mirrors and every proof source; "
                                         "regenerate with `python3 tests/self/run.py --update-lock` only after re-checking "
                                         "proofs/self/IrSemantics.lean against the changed file",
                                         "files": now}, indent=1) + "\n")
        print(f"[ok] S6 wrote {LOCK}")
        return
    if not lock_path.exists():
        H.expect("S6a staleness lock exists", False, f"{LOCK} missing; run with --update-lock after review")
        return
    old = json.loads(lock_path.read_text())["files"]
    changed = sorted(p for p in LOCKED if old.get(p) != now[p])
    H.expect("S6a production/proof sources unchanged since the semantic review (lock)",
             not changed, "changed since lock: " + ", ".join(changed) + " -- re-review IrSemantics.lean/KernelLink.lean, then --update-lock")
# ------------------------------------------------------------------------- main entry

def check(H, fast: bool, update_lock: bool = False) -> None:
    sem_olean = H.OLEAN
    paths = [lean_src(H, n) for n in MODULES]

    # S1 ----------------------------------------------------------------------------------
    ok, detail = build_chain(H, MODULES, H.ROOT, sem_olean, H.lean_path(sem_olean), "sem")
    H.expect("S1 Lean builds IrSemantics, NameFreshness, KernelLink (-DwarningAsError=true)", ok, detail)
    if not ok:
        return

    # S2 ----------------------------------------------------------------------------------
    table: dict[str, str] = {}
    per_module: dict[str, list[str]] = {}
    for n, p in zip(MODULES, paths):
        t = theorem_table(p)
        per_module[n] = [k.split(".")[-1] for k in t]
        table.update(t)
    names = sorted(table)
    missing = [f"{m}.{r}" for m, req in REQUIRED.items() for r in req if r not in per_module[m]]
    H.expect(f"S2a all {sum(len(v) for v in REQUIRED.values())} required theorems exist ({len(names)} theorems in total)",
             not missing and len(names) >= 80, "missing: " + ", ".join(missing))
    scan_bad = []
    for p in paths:
        stripped = re.sub(r"/-.*?-/", "", p.read_text(), flags=re.S)
        stripped = re.sub(r"--.*", "", stripped)
        for needle in H.FORBIDDEN:
            if needle in stripped:
                scan_bad.append(f"{p.name}: {needle!r}")
    H.expect("S2b no proof shortcut tokens in the semantics proof sources", not scan_bad, "; ".join(scan_bad))
    audit_names = names
    probe = H.WORK / "audit_sem.lean"
    probe.write_text("import proofs.self.IrSemantics\nimport proofs.self.NameFreshness\nimport proofs.self.KernelLink\n"
                     + "".join(f"#print axioms {n}\n" for n in audit_names))
    rc, out = H.run("audit_sem", ["lean", str(probe)], env_extra={"LEAN_PATH": H.lean_path(sem_olean)})
    found: dict[str, list[str]] = {}
    for m in re.finditer(r"^'(.+)' depends on axioms: \[([^\]]*)\]\s*$", out, re.M):
        found[m.group(1)] = [a.strip() for a in m.group(2).split(",") if a.strip()]
    for m in re.finditer(r"^'(.+)' does not depend on any axioms\s*$", out, re.M):
        found[m.group(1)] = []
    clean = rc == 0 and all(n in found for n in audit_names) and all(set(v) <= H.KERNEL_AXIOMS for v in found.values())
    H.expect(f"S2c #print axioms: all {len(audit_names)} semantics theorems use only propext/Classical.choice/Quot.sound",
             clean, out[-600:])

    # S3 ----------------------------------------------------------------------------------
    trivial = [n for n, stmt in table.items() if re.search(r":\s*True\s*$", stmt.strip())]
    weak = [t for t, toks in MUST_MENTION.items()
            if not any(all(tok in stmt for tok in toks) for n, stmt in table.items() if n.split(".")[-1] == t)]
    wit = [n for n in names if ".witness_" in n]
    H.expect("S3 non-vacuity: no literal True conclusion, key statements still mention faults/guards/state, "
             f"{len(wit)} witness theorems show the faults are reachable",
             not trivial and not weak and len(wit) >= 6, f"trivial={trivial} weak={weak} witnesses={wit}")
    expected = json.loads((H.ROOT / "proofs/self/statements.pins.json").read_text())
    actual = {name: " ".join(stmt.split()) for name, stmt in table.items()}
    drift = sorted(k for k in set(expected) | set(actual) if expected.get(k) != actual.get(k))
    H.expect("S3c reviewed theorem signatures match (including all hypotheses)",
             not drift, "changed signatures: " + ", ".join(drift))
    rc, out = H.run("semantic_contracts", ["lean", "-DwarningAsError=true", "tests/self/Contracts.lean"],
                    env_extra={"LEAN_PATH": H.lean_path(sem_olean)})
    H.expect("S3b independent callers typecheck and min/cast witnesses evaluate correctly",
             rc == 0, out[-1200:])

    # S4 / S5 -----------------------------------------------------------------------------
    check_agreement(H)
    check_names(H)

    # S7 ----------------------------------------------------------------------------------
    if not fast:
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
            for name, broke, detail in pool.map(lambda m: run_mutant(H, m), MUTANTS):
                H.expect(f"S7 semantic mutant {name} breaks the proofs ({detail})", broke, detail)

    rc, out = H.run("semantic_freshness", [H.RAVEN_IR, "check-lean", "--module", "IrKernel", "ir/kernel", str(H.EXTRACTED)])
    H.expect("S6b production kernel extraction matches the current worker", rc == 0, out[-400:])
    check_lock(H, update_lock)
