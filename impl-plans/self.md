# Raven Lean Self-Verification Plan

## 1. Objective & Anti-Circularity Trust Boundary

Verify core semantic mechanisms of Raven (`ir/`) in Lean 4.36 without circular trust claims, without `sorry`, custom `axiom`, `native_decide`, `@[implemented_by]`, `@[extern]`, `@[csimp]`, or unsound proof shortcuts, and with `-DwarningAsError=true` plus kernel axiom auditing (`#print axioms` allowing only `{propext, Classical.choice, Quot.sound}`).

### Why Naive Self-Verification Is Circular — and How This Plan Breaks the Circle

Extracting an Odin implementation of `raven-ir` through `raven-ir` and proving properties of the extracted Lean file **does not by itself prove `raven-ir` correct**: if `raven-ir`'s frontend or Lean emitter silently dropped a guard or miscompiled an operator, the same translator bug could distort the extracted model.

To avoid circular trust claims, verification is split into **two complementary, explicitly scoped tracks**:

1. **Track 1 — Production Odin Semantic Kernel (`ir/kernel/`) Extracted via `raven-ir` + Three-Way Grounding**:
   - Factor a small, load-bearing, zero-import production Odin package `ir/kernel` directly out of `ir/` (`types.odin`, `eval.odin`, `checks.odin`, `lower.odin`, `emit_lean.odin`, `emit_quint.odin`). Production `ir/` imports and executes `ir/kernel`; it is not a replica or dead code.
   - Extract `ir/kernel` via `bin/raven-ir extract-lean` into `proofs/self/IrKernelExtracted.lean` (gated by `bin/raven-ir check-lean` against tampering and staleness).
   - Prove **independent mathematical contracts** (stated in terms of Lean `Int`/`Nat` and abstract transaction properties, never restating the Odin control flow) in `proofs/self/IrKernelProofs.lean`, including discharging every generated `*_no_fault` obligation of `ir/kernel` itself.
   - **Ground the extraction externally** via three-way differential agreement on boundary and pseudo-random vectors across: (a) native compiled Odin (`odin test ir`), (b) `ir/eval.odin` (`bin/raven-ir lean-vectors`), and (c) real Lean 4 evaluation of `proofs/self/IrKernelExtracted.lean`, plus source-level mutation tests that must break the Lean proofs after re-extraction.

2. **Track 2 — Independent Lean 4 Formalization & Refinement (`proofs/self/{GuardBoundaries,IrSemantics,LoweringRefinement,NameFreshness}.lean`)**:
   - Written directly in Lean 4 **without passing through `raven-ir`**, eliminating translator circularity.
   - Mechanically proves:
     1. Fixed-width integer arithmetic, two's-complement wrapping, checked overflow, division/remainder/shift guard boundaries, and exact soundness of Lean emitter helpers (`raven_ofint_*`, `raven_add_*`, `raven_sub_*`, `raven_mul_*`, `raven_div_*`, `raven_rem_*`, `raven_shl_*`, `raven_shr_*`).
     2. Big-step core IR semantics and **atomic failure** (`callProc` leaves caller state unchanged on any fault, faults and returns absorb trailing statements, short-circuit `&&`/`||` never trigger unreachable RHS faults).
     3. **IR-to-Lean lowering refinement**: simulation between IR big-step execution and `Option`/`StateT` monadic target semantics, soundness of static faultiness classification (`Id.run do` vs `Option`), and soundness of dead-code elision after `stmt_returns`.
     4. **Name freshness & injectivity**: formal proof that identifier mangling and collision-free local/state allocation avoid all Lean reserved keywords, `raven_*` helpers, `[txr][0-9]+` temporaries, and type names, and assign pairwise distinct names to every local and state variable.

### Explicit Trusted Computing Base (TCB) & Non-Claims

Even after all gates pass, the following remain in the TCB and are **never claimed verified**:
- Host OS, hardware, Odin compiler (`odin` + LLVM) and `core:odin/parser`, Lean 4.36 kernel/elaborator, Python 3.13 test runner.
- Unextracted imperative plumbing in `ir/` (`ir/frontend.odin`, `ir/lower.odin`, `ir/json.odin`, `ir/emit_lean.odin`, `ir/emit_quint.odin`, `ir/cmd/main.odin`). Track 2 proves the **mathematical algorithms and lowering rules** these files implement; correspondence between the handwritten Odin code outside `ir/kernel` and the Track 2 formalization is corroborated by targeted unit, differential, and adversarial tests—not a mechanized Odin-to-Lean compiler proof.
- `lean-odin/audit_axioms.mjs` (not edited here; supplemented by a pure-Lean `#print axioms` audit invoked from Python 3.13 with zero Node dependency).

---

## 2. Source Inspection Findings (Concrete Production Bugs & Verification Targets)

Inspection of `ir/{types,frontend,lower,checks,eval,emit_lean,emit_quint}.odin` identified both the right production kernel boundary and **three concrete bugs in `ir/emit_lean.odin`** to fix and cover with proofs and adversarial regression tests:

1. **Local Name Collision on Shadowing (`ir/emit_lean.odin:833-839`)**:
   - `emit_proc` resolves collisions with `if name in used_names { name = fmt.aprintf("%s_%d", name, loc.id) }` once, without checking whether `<name>_<id>` is already in `used_names`.
   - Counterexample: `f :: proc(x: u8, x_2: u8) -> u8 { { x: u8 = 1; return x + x_2 } }` assigns `lnames[0] = "x"`, `lnames[1] = "x_2"`, and `lnames[2] = "x_2"` — silently shadowing parameter `x_2` and returning `2` instead of `1 + x_2`.
2. **State Parameter Shadowing Type Names (`ir/emit_lean.odin:820-828`)**:
   - `used_names` is seeded with `q.ltype` so locals cannot shadow type constructor paths (e.g., `Mode.Open`), but `q.svar = lval(p.state_name)` is inserted without checking `used_names`.
   - Counterexample: `Mode :: enum u8 { A, B }; S :: struct { m: Mode }; step :: proc(Mode: ^S) { Mode.m = .B }` emits `let mut Mode := Mode; Mode := { Mode with m := Mode.B }`, breaking Lean elaboration.
3. **Exhaustive Enum Switch Dead-Default Mismatch (`ir/emit_lean.odin:554-560` vs `732-737`)**:
   - `switch_stmt` omits a `case:` default arm when an enum switch already covers every enum member (`all_covered == true`). However, `stmt_returns` inspects that dropped default arm; if the dead default does not contain a `return`, `stmt_returns` returns `false`, causing `stmts`/`emit_proc` to emit unreachable code after a `match` whose every emitted arm returns.

---

## 3. Scope & File Ownership

Changes are strictly limited to `ir/`, `proofs/self/`, `tests/self/`, `tests/adversarial/self/`, and `impl-plans/self*.md`. No edits to `.mjs` files, `mise.toml`, `cli/`, or external paths. All new scripts are Python 3.13 using stdlib `subprocess` with argument arrays (`shell=False`).

| Path | Role |
| :--- | :--- |
| `ir/kernel/kernel.odin` | Production zero-import semantic kernel (`package ir_kernel`) within `raven-ir`'s verified Odin fragment. |
| `ir/types.odin`, `ir/eval.odin`, `ir/checks.odin`, `ir/lower.odin`, `ir/emit_lean.odin`, `ir/emit_quint.odin` | Wire production `ir/` to `ir/kernel` (`import kernel "kernel"`) and fix the three `emit_lean.odin` freshness / exhaustive-switch bugs. |
| `ir/kernel_test.odin` | Odin unit and differential boundary tests for `ir/kernel` and the `emit_lean.odin` fixes. |
| `proofs/self/IrKernelExtracted.lean` | Generated via `bin/raven-ir extract-lean --module IrKernel ir/kernel -o proofs/self/IrKernelExtracted.lean`. Never hand-edited. |
| `proofs/self/IrKernelProofs.lean` | Universal Lean 4 proofs over `IrKernelExtracted` (arithmetic exactness, `*_no_fault` discharge, guard-elision soundness, atomic `Tx_State` invariants). |
| `proofs/self/GuardBoundaries.lean` | Independent Lean 4 specification of fixed-width widths/ranges/wrapping/checked/div/rem/shift semantics and emitted `raven_*` Lean helper soundness. |
| `proofs/self/IrSemantics.lean` | Independent Lean 4 core IR AST, big-step evaluator, atomic failure, fault/return absorption, and short-circuit theorems. |
| `proofs/self/LoweringRefinement.lean` | Independent Lean 4 `Option`/`StateT` lowering semantics, static faultiness soundness, dead-code elision soundness, and big-step refinement theorems. |
| `proofs/self/NameFreshness.lean` | Independent Lean 4 proof of `lval`/fresh-name disjointness, termination, and pairwise injectivity for locals and `svar`. |
| `tests/self/verify_self.py` | Targeted Python 3.13 verification harness (Odin tests, `check-lean`, `lean-vectors`, Lean `-DwarningAsError=true`, pure-Lean `#print axioms` audit, `bin/raven-lean prove`). |
| `tests/adversarial/self/run_adversarial.py` | Adversarial & mutation Python 3.13 suite (kernel mutants breaking proofs, staleness/tampering gates, `sorry`/custom-axiom/`native_decide`/false-theorem rejections, name-freshness & exhaustive-switch end-to-end extraction checks). |
| `impl-plans/self.md` | This plan. |
| `impl-plans/self-evidence.md` | Measured verification evidence (commands, exit codes, log paths, axiom audits, vector/mutant results, residual TCB gaps). |

---

## 4. Detailed Design

### Phase 1: Production Odin Semantic Kernel (`ir/kernel/kernel.odin`) & `ir/` Wiring

`ir/kernel/kernel.odin` uses **zero imports**, fixed-width types (`u8`, `i64`, `u64`, `bool`), named enums (`enum u8`), value structs, pure procedures, and single-mutable-state (`^Tx_State`) update procedures.

#### 1.1 Data Types
- `Int_Kind :: enum u8 { I8, I16, I32, I64, U8, U16, U32, U64 }`
- `Overflow_Mode :: enum u8 { Wrap, Checked }`
- `Fault_Kind :: enum u8 { None, Div_By_Zero, Div_Overflow, Shift_Range, Overflow }`
- `Arith_Op :: enum u8 { Add, Sub, Mul, Div, Rem, Shl, Shr }`
- `Flow_State :: enum u8 { Running, Returned, Faulted }`
- `Signed_Result :: struct { value: i64, fault: Fault_Kind }`
- `Unsigned_Result :: struct { value: u64, fault: Fault_Kind }`
- `Guard_Plan :: struct { need_overflow: bool, need_div_zero: bool, need_div_overflow: bool, need_shift_range: bool, can_fault: bool }`
- `Tx_State :: struct { committed: u64, working: u64, flow: Flow_State, fault: Fault_Kind }`

#### 1.2 Pure Semantic Procedures (All 8 Fixed-Width Types, Zero `i128`)
- **Width & Bounds**:
  - `int_bits(k: Int_Kind) -> u8` (`8, 16, 32, 64`)
  - `int_signed(k: Int_Kind) -> bool`
  - `int_min_s(k: Int_Kind) -> i64` (`-128`, `-32768`, `-2147483648`, `-9223372036854775808` for `I8..I64`; `0` for unsigned)
  - `int_max_s(k: Int_Kind) -> i64` (`127`, `32767`, `2147483647`, `9223372036854775807` for `I8..I64`; `255`, `65535`, `4294967295`, `0` for unsigned)
  - `int_max_u(k: Int_Kind) -> u64` (`255`, `65535`, `4294967295`, `18446744073709551615` for `U8..U64`; `0` for signed)
  - `in_range_s(k: Int_Kind, v: i64) -> bool` and `in_range_u(k: Int_Kind, v: u64) -> bool`
- **Two's-Complement Wrapping & Casts**:
  - `wrap_u(k: Int_Kind, v: u64) -> u64` (masks with `int_max_u(k)`)
  - `wrap_s(k: Int_Kind, v: i64) -> i64` (masks low `W` bits in `u64` and sign-extends from bit `W-1`)
  - `cast_s_to_u(dst: Int_Kind, v: i64) -> u64` and `cast_u_to_s(dst: Int_Kind, v: u64) -> i64`
- **Overflow-Free Checked/Wrapping Arithmetic**:
  - `eval_neg_s(k, mode, a)`, `eval_neg_u(k, mode, a)`
  - `eval_add_s(k, mode, a, b)` (checked via `b > 0 && a > hi - b` / `b < 0 && a < lo - b` — never overflows `i64`), `eval_add_u(k, mode, a, b)` (`b > max - a`)
  - `eval_sub_s(k, mode, a, b)` (`b > 0 && a < lo + b` / `b < 0 && a > hi + b`), `eval_sub_u(k, mode, a, b)` (`b > a`)
  - `eval_mul_s(k, mode, a, b)` (4-quadrant overflow check using `hi / b`, `lo / a`, `lo / b`, `hi / b` — all provably safe from `/ 0` and `MIN / -1`!), `eval_mul_u(k, mode, a, b)` (`b != 0 && a > max / b`)
  - `eval_div_s(k, a, b)`, `eval_rem_s(k, a, b)` (explicit `b == 0 -> Div_By_Zero` and `a == int_min_s(k) && b == -1 -> Div_Overflow`)
  - `eval_div_u(k, a, b)`, `eval_rem_u(k, a, b)` (explicit `b == 0 -> Div_By_Zero`)
  - `eval_shl_s(k, a, count_s)`, `eval_shl_u(k, a, count_u)`, `eval_shr_s(k, a, count_s)`, `eval_shr_u(k, a, count_u)` (explicit `Shift_Range` check for `0 <= count < bits`)
- **Static Guard-Elision & Obligation Planning**:
  - `can_elide_div_guard_s(k: Int_Kind, rhs_is_lit: bool, rhs_lit: i64) -> bool` (`rhs_is_lit && rhs_lit != 0 && (!int_signed(k) || rhs_lit != -1)`)
  - `can_elide_div_guard_u(rhs_is_lit: bool, rhs_lit: u64) -> bool` (`rhs_is_lit && rhs_lit != 0`)
  - `can_elide_shift_guard_s(k: Int_Kind, rhs_is_lit: bool, rhs_lit: i64) -> bool` (`rhs_is_lit && rhs_lit >= 0 && rhs_lit < i64(int_bits(k))`)
  - `can_elide_shift_guard_u(k: Int_Kind, rhs_is_lit: bool, rhs_lit: u64) -> bool` (`rhs_is_lit && rhs_lit < u64(int_bits(k))`)
  - `plan_binary_guards(op: Arith_Op, k: Int_Kind, mode: Overflow_Mode, rhs_is_lit: bool, rhs_signed: bool, rhs_lit_s: i64, rhs_lit_u: u64) -> Guard_Plan`
- **Atomic Commit / Flow Machine (`^Tx_State` State_Update procedures)**:
  - `tx_begin(tx: ^Tx_State, initial: u64)`
  - `tx_write(tx: ^Tx_State, next_state: u64)` (writes `working` only if `flow == .Running`)
  - `tx_apply_fault(tx: ^Tx_State, fk: Fault_Kind)` (transitions `.Running -> .Faulted` on non-`.None` fault; latches first fault; never overrides `.Returned`)
  - `tx_return(tx: ^Tx_State)` (transitions `.Running -> .Returned`; ignored once `.Faulted`)
  - `tx_should_commit(tx: Tx_State) -> bool` (`tx.flow != .Faulted && tx.fault == .None`)
  - `tx_result_state(tx: Tx_State) -> u64` (`tx.working` iff `tx_should_commit(tx)` else `tx.committed`)

#### 1.3 Production Wiring in `ir/`
- `ir/types.odin`: `int_bits`, `int_signed`, `wrap_to` (for values in 64-bit range), and `in_range` delegate to `ir/kernel` (via small conversion helper between `ir.Int_Kind` and `kernel.Int_Kind`, preserving existing public `ir` API and JSON schema unchanged).
- `ir/eval.odin`: typed `Unary` (`.Neg`), `Binary` (`.Add`, `.Sub`, `.Mul`, `.Div`, `.Rem`, `.Shl`, `.Shr`), `Cast` (between fixed-width ints), and `call_proc` commit/rollback (`tx_begin`, `tx_write`, `tx_apply_fault`, `tx_should_commit`) execute directly through `ir/kernel`.
- `ir/emit_lean.odin` & `ir/emit_quint.odin`: division/remainder and shift guard-elision decisions call `kernel.can_elide_div_guard_*` / `kernel.can_elide_shift_guard_*` (or `kernel.plan_binary_guards`).
- `ir/emit_lean.odin`: apply the three surgical fixes from Section 2:
  1. Disambiguate `q.svar` against `used_names` (including `q.ltype`).
  2. Loop local disambiguation until the candidate name is absent from `used_names` (`<base>_<id>`, then `<base>_<id>_<k>`).
  3. Update `stmt_returns` to ignore a dead `is_default` arm on an enum `Switch_Stmt` when all enum members are covered.

#### 1.4 Track 1 Proofs (`proofs/self/IrKernelProofs.lean`)
Imports `proofs.self.IrKernelExtracted` (extracted by `bin/raven-ir extract-lean --module IrKernel ir/kernel -o proofs/self/IrKernelExtracted.lean`) and proves:
- `int_bounds_spec`: exact `2^(W-1)` / `2^W - 1` mathematical bounds for all 8 `Int_Kind`s.
- `wrap_u_exact` / `wrap_s_exact`: exact agreement with `Int.emod` / `Int.bmod`.
- `eval_add_s_exact`, `eval_sub_s_exact`, `eval_mul_s_exact`, `eval_neg_s_exact` (and unsigned counterparts):
  - In `.Checked` mode: returns `Fault_Kind.None` with exact mathematical result iff the mathematical `Int` result lies in `[lo, hi]`, and returns `Fault_Kind.Overflow` otherwise.
  - In `.Wrap` mode: always returns `Fault_Kind.None` with the exact wrapped two's-complement result.
- `eval_mul_s_no_fault` / `eval_mul_u_no_fault` (and any other generated `*_no_fault` obligations of `IrKernel`): universally discharged so `IrKernel` itself is proved free of internal division/shift faults on all inputs!
- `eval_div_s_exact`, `eval_rem_s_exact`, `eval_div_u_exact`, `eval_rem_u_exact`, `eval_shl_*_exact`, `eval_shr_*_exact`: exact fault iff boundary violated, exact truncating div/rem or arithmetic/logical shift otherwise.
- `can_elide_div_guard_s_sound`, `can_elide_div_guard_u_sound`, `can_elide_shift_guard_s_sound`, `can_elide_shift_guard_u_sound`: elision implies zero faults for all LHS values in range.
- `tx_reachable_atomic`, `tx_fault_rolls_back`, `tx_fault_latches`, `tx_return_absorbs`: inductive reachability proof over `tx_begin`, `tx_write`, `tx_apply_fault`, `tx_return` showing that any fault rolls back `tx_result_state` to `initial`, and any non-faulting sequence commits the last write prior to `tx_return`.

---

### Phase 2: Independent Lean 4 Semantics, Refinement & Freshness Proofs (`proofs/self/`)

All four modules below are **handwritten independent Lean 4 specifications** with zero dependency on `IrKernelExtracted.lean`:

1. **`proofs/self/GuardBoundaries.lean`**:
   - Defines mathematical `WidthKind` (`i8..i64`, `u8..u64`), `minVal`, `maxVal`, `inRange`, `wrapMath`, `checkedArith`, `guardedDiv`, `guardedRem`, `guardedShift`.
   - Defines exact models of Lean emitter helpers (`ofInt`, `checkedAdd`, `checkedSub`, `checkedMul`, `guardedDiv`, `guardedRem`, `guardedShl`, `guardedShr`) over native Lean `UInt8..64` / `Int8..64`.
   - Proves helper soundness for all 8 widths (including `Int.ediv a (2^n) = Int.fdiv a (2^n)` for `0 ≤ n < W`, proving Lean `/` matches Odin arithmetic `>>` on negative signed integers).
   - Proves sharp boundary lemmas at `MIN`, `MAX`, `MIN / -1`, `0`, `shift = -1`, `shift = 0`, `shift = W - 1`, `shift = W`.

2. **`proofs/self/IrSemantics.lean`**:
   - Core IR AST (`IrExpr`, `IrStmt`, `IrProc`, `IrModule`) covering literals, locals, state read, nested struct/field paths, unary/binary ops (`.Wrap`/`.Checked`, short-circuit `&&`/`||`), casts, `min`/`max`/`clamp`, `LocalDecl`, `Assign`, `If`, exhaustive `Switch`, `Return`, `UpdateCall`, `Block`, with finite call-depth fuel (mirroring acyclic call graph).
   - Big-step evaluator (`evalExpr`, `execStmt`, `execStmts`, `callProc`) mirroring `ir/eval.odin` (working-copy clone + commit iff `Fault.none`).
   - Core theorems:
     - `callProc_fault_preserves_state`: atomic rollback on any fault at any nesting depth.
     - `execStmts_fault_absorbs`: trailing statements after a fault never execute.
     - `execStmts_return_absorbs`: trailing statements after a return never execute.
     - `evalBinary_and_short_circuit` / `evalBinary_or_short_circuit`: short-circuit avoids faulting RHS.
     - `evalExpr_preserves_state`: expressions are observationally pure.

3. **`proofs/self/LoweringRefinement.lean`**:
   - Imports `proofs.self.GuardBoundaries` and `proofs.self.IrSemantics`.
   - Models the `emit_lean.odin` target semantics:
     - Monadic `Option` expression/statement evaluation (`lowerEvalExpr`, `lowerExecStmt`, `lowerExecStmts`) with `StateT`-style state threading (`Option (State × Env × Option Val)`).
     - Static faultiness predicate (`exprMayFault`, `stmtMayFault`, `procMayFault`).
     - Exhaustive return analysis (`stmtReturns`, `listReturns`) and dead-code elision transform (`pruneDeadStmts`).
   - Core refinement theorems:
     - `lowerEvalExpr_refines`: `lowerEvalExpr = some v ↔ evalExpr = .ok v` and `lowerEvalExpr = none ↔ evalExpr = .fault _`.
     - `stmtReturns_sound`: if `stmtReturns s = true`, `execStmt s` never finishes in `.normal` flow (only `.returned` or `.fault`).
     - `pruneDeadStmts_preserves_semantics`: dropping statements after a `stmtReturns` statement preserves exact big-step semantics (justifying `emit_lean.odin:608-610`).
     - `procMayFault_sound`: if `procMayFault p = false`, `callProc` never faults (justifying `Id.run do` non-`Option` emission).
     - `lowerCallProc_refines_callProc`: exact simulation of state, return value, and atomic failure (`none` on fault, `some (s', r)` on success).

4. **`proofs/self/NameFreshness.lean`**:
   - Formalizes `leanReserved` (exact keyword/prelude set from `ir/emit_lean.odin`), `isTemp` (`[txr][0-9]+`), `isHelper` (`raven_*`), `lval`, and the loop-based fresh allocator `allocFresh` / `allocProcNames` matching the fixed `ir/emit_lean.odin`.
   - Core theorems:
     - `lval_disjoint_reserved`, `lval_disjoint_temp`, `lval_disjoint_helper`.
     - `suffix_preserves_disjoint`: appending `_<n>` to `lval s` stays disjoint from `leanReserved`, `isTemp`, and `isHelper`.
     - `allocFresh_fresh`: output name is strictly `∉ used` (termination proved structurally with fuel `used.length + 1`, plus pigeonhole theorem showing fuel is always sufficient).
     - `allocProcNames_nodup_and_safe`: state variable `svar` and all local IDs receive pairwise distinct Lean names, all disjoint from `typeNames`, `leanReserved`, `isTemp`, and `isHelper`.

---

## 5. Executable Acceptance Criteria

All acceptance commands run in the foreground via `mise exec -- ...` (no Bash/Perl/JS scripts written; no backgrounding; complete exit codes and logs recorded in `impl-plans/self-evidence.md`).

### Positive & Soundness Gates (`tests/self/verify_self.py`)
1. **Kernel IR Check & Extraction Staleness Gate**:
   - `mise exec -- bin/raven-ir check ir/kernel` exits `0`.
   - `mise exec -- bin/raven-ir check-lean --module IrKernel ir/kernel proofs/self/IrKernelExtracted.lean` exits `0` (`ok proofs/self/IrKernelExtracted.lean is the Lean extraction of ir/kernel`).
2. **Targeted Odin Unit & Parity Tests**:
   - `mise exec -- odin test ir -custom-attribute:raven_checked,raven_wrap -out:.raven/self/ir_test` exits `0` with 0 memory leaks and 0 failures (covering `ir/kernel_test.odin`, existing `ir` tests, and `emit_lean.odin` regression tests).
3. **Differential Grounding (`ir/eval.odin` vs `IrKernelExtracted.lean` in Real Lean)**:
   - `mise exec -- bin/raven-ir lean-vectors --module IrKernel --import proofs.self.IrKernelExtracted --seed 1 --count 64 ir/kernel -o .raven/self/ir_kernel_vectors.lean` exits `0`.
   - `mise exec -- lean -DwarningAsError=true .raven/self/ir_kernel_vectors.lean` (with `LEAN_PATH=.raven/olean`) exits `0` (all `#guard` vectors pass in Lean 4).
4. **Real Lean Compilation (`-DwarningAsError=true`) & Pure-Lean `#print axioms` Audit**:
   - Every file in `proofs/self/{IrKernelExtracted,IrKernelProofs,GuardBoundaries,IrSemantics,LoweringRefinement,NameFreshness}.lean` compiles with `mise exec -- lean -DwarningAsError=true --root=. -o .raven/olean/proofs/self/<Name>.olean proofs/self/<Name>.lean` exiting `0`.
   - Pure-Lean `#print axioms` check on every theorem in all 5 proof modules confirms:
     - Non-zero theorem count in each proof module.
     - Every theorem depends ONLY on a subset of `{propext, Classical.choice, Quot.sound}` (zero `sorryAx`, zero `Lean.ofReduceBool`, zero `Lean.trustCompiler`, zero custom axioms).
     - Zero occurrences of forbidden proof shortcuts (`sorry`, `admit`, `axiom `, `native_decide`, `@[implemented_by`, `@[extern`, `@[csimp`, `debug.skipKernelTC`) across `proofs/self/`.
   - `mise exec -- bin/raven-lean prove proofs/self/<Mod>.lean` exits `0` for each of the 5 proof modules.
5. **Unified Self-Verification Runner**:
   - `mise exec -- python3 tests/self/verify_self.py` runs Steps 1–4 end-to-end, writes complete logs under `.raven/self/`, and exits `0`.

### Adversarial & Non-Vacuity Gates (`tests/adversarial/self/run_adversarial.py`)
`mise exec -- python3 tests/adversarial/self/run_adversarial.py` runs all negative/mutation checks in isolated temporary directories under `.raven/self/adversarial/` (never modifying checked-in files) and exits `0` only if **every** adversarial case fails where expected or passes its regression check:

1. **Kernel Mutation Non-Vacuity (4 mutants)**:
   - M1 (`eval_add_s` signed overflow boundary off-by-one) -> re-extract -> `IrKernelProofs.lean` MUST fail Lean typechecking (exit `≠ 0`).
   - M2 (`can_elide_div_guard_s` omits `lit != -1`) -> re-extract -> `IrKernelProofs.lean` MUST fail Lean typechecking (exit `≠ 0`).
   - M3 (`eval_shl_u` / `can_elide_shift_guard_u` uses `<= bits` instead of `< bits`) -> re-extract -> `IrKernelProofs.lean` MUST fail Lean typechecking (exit `≠ 0`).
   - M4 (`tx_result_state` commits `working` on `.Faulted`) -> re-extract -> `IrKernelProofs.lean` MUST fail Lean typechecking (exit `≠ 0`).
2. **Staleness & Tampering Rejection**:
   - Hand-edited copy of `proofs/self/IrKernelExtracted.lean` -> `bin/raven-ir check-lean` MUST fail (exit `≠ 0`).
   - Stale copy against modified `kernel.odin` -> `bin/raven-ir check-lean` MUST fail (exit `≠ 0`).
3. **Proof Shortcut & False-Theorem Rejection**:
   - Temp proof containing `sorry` -> MUST fail `lean -DwarningAsError=true` AND `#print axioms` audit.
   - Temp proof declaring custom `axiom` -> MUST fail `#print axioms` audit and `bin/raven-lean prove`.
   - Temp proof using `native_decide` -> MUST fail `#print axioms` audit (`Lean.ofReduceBool`/`Lean.trustCompiler`) and `bin/raven-lean prove`.
   - Temp proof asserting a false theorem over `IrKernelExtracted` -> MUST fail `lean -DwarningAsError=true`.
4. **End-to-End Name-Freshness & Exhaustive-Switch Extraction Regressions**:
   - Extract adversarial Odin fixtures (shadowed `x` colliding with `x_2`, state param named `Mode`/`S`, multiple `return update_call(...)` alongside `_ret_2`, Lean keywords/temps/`raven_*` locals, exhaustive enum switch with dead non-returning `case:`) with `bin/raven-ir extract-lean`, compile with `lean -DwarningAsError=true`, and verify extracted Lean `#guard` outputs match `ir/eval.odin` and native Odin bit-for-bit.

---

## 6. Execution Sequence & Handoff

1. **Kernel Step**: Implement `ir/kernel/kernel.odin`, wire `ir/{types,eval,checks,lower,emit_lean,emit_quint}.odin`, fix the three `ir/emit_lean.odin` bugs, add `ir/kernel_test.odin`, extract `proofs/self/IrKernelExtracted.lean`, prove `proofs/self/IrKernelProofs.lean`, and verify with `odin test ir`, `check-lean`, `lean-vectors`, and Lean axiom checks.
2. **Semantics Step**: Implement and prove `proofs/self/{GuardBoundaries,IrSemantics,LoweringRefinement,NameFreshness}.lean`, plus `tests/self/verify_self.py` and `tests/adversarial/self/run_adversarial.py`, and record measured outputs in `impl-plans/self-evidence.md`.
3. **Review & Fix Steps**: Independently audit every proof, trust boundary, mutant, and adversarial edge case; resolve any findings without weakening assertions; re-run targeted positive and adversarial suites and update `impl-plans/self-evidence.md`.
