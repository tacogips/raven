# Raven Independent Implementation Review (Neon)

Review of the actual implementation against `AGENTS.md`, `impl-plans/scope.md`, `impl-plans/roadmap.md`, and `impl-plans/parity.md`. No implementation files were modified. All soundness findings below were reproduced against the real host toolchain (Odin `dev-2026-12`, Quint `0.35.0`, Lean `4.36.0`, `bin/raven-ir`, `bin/raven-quint`, `bin/raven-lean`) with complete foreground logs preserved under `.raven/neon-review/`.

The observations and reproductions describe the original review. Inline line numbers also refer to that review. Source links use the [earliest committed snapshot](https://github.com/tacogips/raven/tree/111b500e84aa6629661d85524299625d313fa2a8), which already incorporates some fixes.

## 1. Scope & Parity Compliance Summary

| Scope / Parity Area | Status | Notes |
|---|---|---|
| **1. Preserve Stage 1, CLI, skills, CI** | Mostly met | Native Odin CLI (`cli/`), `mise.toml`, `.github/workflows/verify.yml`, and byte-identical `.claude/skills` / `.codex/skills` are intact; zero Bash/JS/TS/Perl scripts remain. Minor doc/task drift: `README.md:352` points to nonexistent `impl-plans/integration.md` (should be `impl-plans/evidence.md`); `mise run verify` (`cli/main.odin:48`) runs only Stage 1 (unlike `roadmap.md:321`, while `mise run test` runs all stages). |
| **2. Fail-closed ITF decoder (`quint-odin`)** | Strong | `json_strict.odin` and `itf.odin` enforce strict RFC 8259, exact `Big_Int` text, duplicate-key/set/map checks, sentinel validation, `vars` schema matching, and arena ownership. Minor gaps in `value_equal(.Set)` / `check_set` symmetry and failure-path leak reporting (R9). |
| **3. Quint Connect drivers, codegen, shrinker** | Strong | `codegen.py`, `driver.odin`, and byte-preserving `shrink.py` cover `counter_declarative` and `kv_lease` with checked-in freshness passing. Minor codegen race on `.raven/{base}.typechecked.json` and missing `Action` name reservation for `{"vars": [...]}` (R9). |
| **4. Hardened Lean ABI, init, axiom audit** | **Soundness gaps** | Dual-source ABI check (`Audit.lean` + `bindings.py`) and kernel replay are strong, **but** `Audit.lean` accepts `unsafe def` (including `@[export] unsafe def`) and only checks `@[implemented_by]`/`@[extern]`/`@[csimp]` on `md.constNames` (bypassed via transitive import on `LEAN_PATH` in `raven-lean build`); multi-library `runtime.c` calls `lean_io_mark_end_initialization()` per library (R3, R9). |
| **5. Quint × Lean × Odin contract** | Met (minor gap) | Three-way `rate_limiter` contract and mutants are solid; `quint-odin/contract.odin:58` still uses an unchecked `tr.states[i].(Record)` assertion and `contract_cli` skips leak checks on failure return (R9). |
| **6. Source-located typed IR (`raven-ir`)** | **Soundness gaps (advanced)** | Core fragment is well-hardened and self-kernel arithmetic (`ir/kernel`) is proven. In the advanced fragment (`--fragment=advanced`), slice-mutation classification has three bypasses (R1), `Return_Stmt` borrow writeback drops mutations (R2), range-bound stability misses slice-mutating calls in `hi` (R6), loop analysis misses `State`-rooted slice mutations (R7), and `eval.odin` truncates exact `Div`/`Rem` in measures to 64 bits (R8). |
| **7. IR → Executable Quint extraction** | **Soundness gaps (advanced)** | Core extraction passes freshness and `fable-quint`. Advanced Quint extraction (`ir/emit_quint.odin`) never received the `fable-advanced` fixes: ignores `Struct_Lit.order`, skips loop invariants when `--check-invariants` is off, runs checked invariants in exact math instead of wrapping arithmetic, faults on post-exit measure errors, and skips `wrap_fn` on widening `Cast` in exact mode (R4). |
| **8. IR → Lean 4 extraction & proofs** | **Soundness gaps (advanced)** | Core extraction (`ir/emit_lean.odin`) and Stage 8/9/self proofs are strong and fresh. Advanced Lean extraction (`ir/emit_lean_adv.odin`) missed `fix-lean.md` name-hygiene fixes (causing silent parameter shadowing and compile failures, R5) and fails to compile on `State`-rooted slice mutations inside loops (R7). |
| **9. Realistic examples, CI, skills, template** | Met (evidence/test gaps) | `tab_focus`, `bounded_layout`, `gate_controller`, `lamp_timer`, and `ir/kernel` extractions and codegen adapters are all currently fresh. Remaining gaps: no adversarial suites for `emit_lean_adv.odin` or advanced Quint semantics; `tests/template_checkout.py` omits `.lean` (`Audit.lean`) from source-drift checks; `evidence.md` reflects separate integration runs rather than one clean full `mise run test`. |

---

## 2. Actionable Soundness & Correctness Findings

### R1 [CRITICAL] Incomplete slice-mutation classification causes silent mutation drops and aliasing/short-circuit bypasses

**Where**: [ir/frontend.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/frontend.odin#L429-L434), [ir/borrow.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/borrow.odin#L1251-L1285), [ir/advanced.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/advanced.odin#L805-L888).

**Root cause**:
1. **Scoped borrows of slice elements (`p := &xs[0]; p^ = 42`)**: `classify_borrow_slices`, `classify_slice_mutation`, and `finalize_param_modes` all run *before* `check_borrows` inserts `Borrow_Writeback`, and `mark_slice_borrows` ignores `p.borrows` / `Borrow_Writeback`.
2. **`Borrow_Call.state` targeting a slice element (`inc_box(&xs[0])`)**: `mark_slice_borrows` iterates `n.args` only and never inspects `n.has_state` / `n.state`.
3. **Nested field/index paths through a slice parameter (`bump(hs[0].arr[:])`)**: `slice_param_root` walks only `Slice_Expr -> Local_Ref` and returns `-1` on `Field_Read` or `Index_Read`.

**Impact**: In all three patterns, `xs.mutates` remains `false` and `param_modes[i]` is finalized as `.Shared_Slice`. Consequently:
- **Aliasing bypass**: Passing overlapping slices (`alias_bypass(a[:], a[:])`) is accepted without `E_ALIAS_OVERLAP`.
- **Backend-gate bypass**: `has_mut_call` (`ir/backend_gate.odin:182`) returns `false`, allowing short-circuit `flag && bump_scoped_true(a[:])` to extract to both Quint and Lean.
- **Silent semantic corruption**: Both Quint and Lean omit the out-parameter and writeback for `xs`, silently dropping the mutation while native Odin updates the array.

**Measured reproduction** (`.raven/neon-review/probes.log`, `probes3.log`):
- `p_s1a` (`p := &xs[0]; p^ = 42`): `raven-ir check` exit 0; Native Odin returns `caller=42, alias=42`; Quint and Lean return `1` and `1` (and `alias_bypass(a[:], a[:])` is accepted).
- `p_s1b` (`inc_box(&xs[0])`): `raven-ir check` exit 0; Native Odin returns `2`; Quint and Lean return `1`.
- `p_s1c` (`bump(hs[0].arr[:])`): `raven-ir check` exit 0; Native Odin returns `77`; Quint and Lean return `1`.
- `p_s4_s1a` (`flag && bump_scoped_true(a[:])`): `extract-quint` exit 0, `extract-lean` exit 0 (bypassing `backend_gate.odin`).

**Action**:
- In `ir/borrow.odin`, inspect `Borrow_Call.state` when `n.has_state`, and inspect every `Borrow_Info` whose `source` is rooted at a slice parameter (and transitively writes through it).
- In `ir/advanced.odin`, extend `slice_param_root` to walk `Field_Read` and `Index_Read` in addition to `Slice_Expr`.
- Run a joint fixed point over `classify_borrow_slices` + `classify_slice_mutation` (accounting for scoped-borrow writes, including slice-writing calls on a scoped borrow) *before* `finalize_param_modes` and `check_borrows`, and assert in `validate_module` that no `Borrow_Writeback` targets a `.Shared_Slice` parameter.

---

### R2 [CRITICAL] `Return_Stmt` emits `Borrow_Writeback` before evaluating the return expression, dropping mutations

**Where**: [ir/borrow.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/borrow.odin#L1085-L1105).

**Root cause**:
```odin
case Return_Stmt:
    for k := len(bc.active) - 1; k >= 0; k -= 1 {
        if !bc.active[k].dead {
            emit_writeback(bc, bc.active[k], s.span, out)
        }
    }
    append(out, s)
```
When `return` evaluates a slice-mutating call rooted at an active scoped borrow (e.g., `p := &s.box; return bump_ret(p.arr[:])`), `Borrow_Writeback{p, s.box}` runs *before* `bump_ret(p.arr[:])`. The unmodified `p` is copied back to `s.box`, then `bump_ret` mutates the dead local `p` and returns, discarding the state update.

**Measured reproduction** (`.raven/neon-review/probes2.log`, `probes3.log`):
- `p_s3b` (`p := &s.box; return bump_ret(p.arr[:])`): `raven-ir check` exit 0; Native Odin produces `ret=88 s.box.arr[0]=88`; both Quint and Lean produce `({box := {arr := [1, 2]}}, 88)` — silently dropping the state mutation.

**Action**: Whenever `Return_Stmt.value != nil` and any active borrow is live, hoist the return expression into a fresh local temporary (`_ret_wb := expr`), then emit all `Borrow_Writeback` statements, then emit `Return_Stmt{_ret_wb}`. (Also check `Break_Stmt`/`Continue_Stmt` — those carry no expressions, so they are safe.)

---

### R3 [CRITICAL] Lean axiom/definition audit accepts `unsafe def` and misses `@[implemented_by]` / `@[extern]` / `@[csimp]` in imported modules

**Where**: [lean-odin/Audit.lean](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/lean-odin/Audit.lean#L49-L96), [cli/lean.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/cli/lean.odin#L234-L250), [cli/lean.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/cli/lean.odin#L301-L318).

**Root cause**:
1. **`unsafe def` not rejected**: `Audit.lean` iterates `md.constants` checking `.axiomInfo`, `collectAxioms`, `getImplementedBy?`, `isExtern`, and `CSimp`, but never checks `info.isUnsafe`. `Kernel.Environment.replay` replays declarations into the kernel environment without rejecting `unsafe` declarations.
2. **Transitive imports unchecked for code-replacing attributes**: `Audit.lean` checks `getImplementedBy?`, `isExtern`, and `CSimp` only on `md.constNames` (the single audited file), not on declarations reachable from imported modules. While `raven-lean prove` audits local imports under `RAVEN_LEAN_SRC` via `lean_build_module`, `raven-lean build`/`run`/`bindings` do *not* isolate `LEAN_PATH` in a private scratch directory and do *not* call `lean_build_imports`. Any `.olean` on `LEAN_PATH` (including `.raven/olean`) can supply an `@[implemented_by]`/`@[extern]`/`@[csimp]` helper that executes different code from what `Main.lean` proves.

**Measured reproduction** (`.raven/neon-review/probes2.log`, `probes4.log`):
- `UnsafeExport.lean` containing `@[export raven_unsafe_fn] unsafe def evil (x : UInt32) : UInt32 := x + 1` and `theorem trivial_thm : True := trivial`: `python lean-odin/audit_axioms.py axioms` exited **0** (`axiom audit ok ... only propext/Classical.choice/Quot.sound`).
- `s10_build/Main.lean` importing precompiled `Helper.olean` containing `@[implemented_by evil] def spec_fn (x : UInt32) : UInt32 := x` and proving `theorem sneaky_id (x : UInt32) : sneaky x = x := rfl`: `python lean-odin/audit_axioms.py axioms` with `LEAN_PATH=.raven/neon-review/s10_build` exited **0** (`axiom audit ok`).

**Action**:
- In `lean-odin/Audit.lean`, reject any declaration with `info.isUnsafe == true` (and consider rejecting `opaque` / `partial` on `@[export]` declarations).
- In `lean-odin/Audit.lean`, either reject non-core imports during `build`/`bindings` (`md.imports` restricted to Lean stdlib when standalone) or transitively walk non-Init/Std/Lean imported constants (or all constants referenced by `md.constNames`) for `isUnsafe`, `getImplementedBy?`, `isExtern`, and `CSimp`.
- In `cli/lean.odin`, strip `.raven/olean` / `RAVEN_LEAN_OLEAN` from `LEAN_PATH` (or enforce standalone no-local-imports) for `build`/`run`/`bindings`.

---

### R4 [HIGH] Advanced Quint extraction (`ir/emit_quint.odin`) diverges from IR eval, Lean, and native Odin in 4 places

**Where**: [ir/emit_quint.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/emit_quint.odin#L596-L601), [ir/emit_quint.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/emit_quint.odin#L627-L640), [ir/emit_quint.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/emit_quint.odin#L1441-L1497).

**Root cause** (all four correspond to `fable-advanced` fixes applied to `eval.odin` and `emit_lean_adv.odin` but omitted in `emit_quint.odin`):
1. **`Struct_Lit.order` ignored (line 631, F4)**: Iterates `n.fields` in declaration order instead of source order `n.order[k]`. For `Pair{b = bump(x[:]), a = x[0]}`, Native Odin, IR eval, and Lean return `{a = 99, b = 7}`, while Quint returns `{a = 1, b = 7}` (wrong value; also wrong fault precedence when two fields fault).
2. **Loop invariants skipped when `--check-invariants` is false (line 1436, F9)**: `eval.odin:735` and `emit_lean_adv.odin:1632` always evaluate `spec.invariant` for native faults (`Div_By_Zero`, `Index_OOB`). Quint checks `if n.decreases != nil || (q.check_inv && len(n.invariants) > 0)`, skipping invariants entirely when `q.check_inv == false`.
3. **Loop invariants evaluated in exact arithmetic instead of native wrapping arithmetic (line 1440, F11)**: `emit_quint` sets `q.exact = true` for `n.invariants`, whereas `eval.odin:227` and `emit_lean_adv.odin:1633` use wrapping program arithmetic (`exact = false, native = true`). In `inv_wrap` (`spec.invariant(x + 1 == 0)` at `x = u32::MAX`), Native Odin, IR eval, and Lean pass, while Quint with `--check-invariants` falsely faults `Invariant_Violation`.
4. **Post-iteration measure faults latched after the last iteration (line 1476, F10)**: `eval.odin:763` and `emit_lean_adv.odin:1663` ignore a measure fault after `post` (deferring it to the next iteration if `cond` still holds). Quint latches `mn.f` unconditionally, so `spec.decreases(10 / i)` when `i` reaches `0` and exits falsely faults `Div_By_Zero` in Quint while succeeding in Native Odin, IR eval, and Lean.
5. **Widening `Cast` skips `wrap_fn` in exact mode (lines 593–597)**: When `q.exact == true`, an operand of type `u32` (such as `x - b` at `x = 0, b = 1`) can evaluate to `-1` outside `u32` bounds. `emit_quint` treats `u32 -> u64` as a no-op widening cast and leaves `-1` unwrapped (`Measure_Negative`), whereas `eval.odin:289` and `emit_lean_adv.odin:591` wrap it into `u64` (`2^64 - 1`, `Except.ok 1`).

**Measured reproduction** (`.raven/neon-review/probes.log`, `probes2.log`, `probes3.log`):
- `p_s5a`: Native `a=99 b=7`, Lean `Except.ok { a := 99, b := 7 }`, Quint failed `assert(make_pair([1, 2]).ret.a == 99)`.
- `p_s5bc`: Lean returned `Div_By_Zero`, `Except.ok 0`, `Except.ok 0`; Quint failed `inv_div_zero(1).fault == "Div_By_Zero" and post_measure_div0.fault == ""`, and with `--check-invariants` failed `inv_wrap.fault == ""`.
- `p_s5d`: Lean returned `Except.ok 1`; Quint passed `assert(cast_measure(0, 1).fault == "Measure_Negative")`.

**Action**:
- Evaluate `Struct_Lit` fields in `n.order[k]` order before assembling `{ f0: v0, ... }`.
- Add `q.native: bool` to `Q` (suppressing `Checked` `.Overflow` while still wrapping and checking `/`, `%`, indexing), always evaluate `n.invariants` with `q.native = true, q.exact = false`, and only attach `.Invariant_Violation` when `q.check_inv` is true.
- After `post`, ignore `mn.f` and only check `not(nm < m_cur)` when `mn.f == ""` (matching `eval.odin:763`).
- In `Cast`, never skip `wrap_fn` when `q.exact` is true.

---

### R5 [HIGH] Advanced Lean emitter (`ir/emit_lean_adv.odin`) missed `fix-lean.md` name-hygiene fixes, causing silent shadowing and compile errors

**Where**: [ir/emit_lean_adv.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/emit_lean_adv.odin#L459-L464), [ir/emit_lean_adv.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/emit_lean_adv.odin#L1756-L1780), [ir/emit_lean_adv.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/emit_lean_adv.odin#L1833-L1838), [ir/emit_lean_adv.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/emit_lean_adv.odin#L2035-L2042).

**Root cause**: Fixes F1–F4, F9, F10, and F12 from `impl-plans/fix-lean.md` were applied to core `ir/emit_lean.odin` only, not to `ir/emit_lean_adv.odin`:
1. **Silent parameter shadowing (F3)**: `la_prepare_proc` renames a colliding local only once (`if name in used_names { name = fmt.aprintf("%s_%d", name, loc.id) }`) without checking whether `<name>_<id>` is already in `used_names` (or is a parameter).
2. **Namespace shadowing (F1/F2)**: `used_names` does not reserve `q.ns`, and calls in `la_call_term` (line 462) and `la_emit_no_fault` (line 1841) omit `_root_.`.
3. **Quoted non-ASCII identifiers (F9)**: `fmt.aprintf("%s_%d", name, loc.id)` emits `«δ»_2` instead of `«δ_2»`.
4. **Derived instance name collisions (F10) & always-faulting literal warnings (F12)**: Constants/procedures use `lval` instead of `decl_name` (missing `instRepr<T>`/`instDecidableEq<T>`/`instInhabited<T>` protection), and `W_ALWAYS_FAULTS` is never emitted.

**Measured reproduction** (`.raven/neon-review/probes3.log`, `probes4.log`):
- `p_s9d` (parameter `x_3` + shadowed local `x` at id 3): `emit_lean_adv` emitted `let mut x_3 : UInt32 := x_3` followed by `raven_add_u32 x_3 x_3` — **compiles with zero warnings and silently shadows parameter `x_3`** (any distinct value assigned to inner `x` corrupts reads of parameter `x_3`).
- `p_s9b` (parameter named `PS9b`): Lean compilation failed (`Invalid field 'helper'`, `Invalid field 'use_ns'`).
- `p_s9c` (shadowed non-ASCII local `δ`): Lean compilation failed (`unexpected token '←'`).

**Action**: Share the name allocator (rename loop, `suffixed`, `decl_name`, reserving `q.ns` + `_root_`, `_root_.` call qualification, and `W_ALWAYS_FAULTS`) between `ir/emit_lean.odin` and `ir/emit_lean_adv.odin`.

---

### R6 [HIGH] `range_bound_stable` accepts slice-mutating calls in the upper bound of `for i in lo ..< hi`

**Where**: [ir/advanced.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/advanced.odin#L603-L609).

**Root cause**: To fix F1 from `fable-advanced`, `lower_range` rejects a non-constant upper bound `hi` when the loop body can mutate something `hi` reads. However, `range_bound_stable` accepts `case Call` whenever the *body* does not write the call's arguments—ignoring that the call inside `hi` itself can mutate a slice! Because native Odin re-evaluates `hi` before every iteration (including the final false check), `for i in u32(0) ..< bump_hi(a[:])` calls `bump_hi` 4 times in native Odin, whereas IR eval, Quint, and Lean freeze `_hi` once and call `bump_hi` only once.

**Measured reproduction** (`.raven/neon-review/probes.log`, `probes3.log`):
- `p_s7` (`for i in u32(0) ..< bump_hi(a[:])`): `raven-ir check` exit 0; Native Odin prints `a[0]=4`; Lean (and IR eval) return `Except.ok 1`.

**Action**: In `range_bound_stable`, reject `Call` expressions that take any slice argument (conservative, matching `bw_mark_slice_args`, since `classify_slice_mutation` has not run yet during lowering) — or reject any non-pure/slice-taking call in range bounds.

---

### R7 [HIGH] `State`-rooted slice mutations inside loops (`bump(s.arr[:])`) are missed by loop analysis and break Lean extraction

**Where**: [ir/advanced_loops.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/advanced_loops.odin#L296-L330), [ir/emit_lean_adv.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/emit_lean_adv.odin#L337-L366), [ir/emit_lean_adv.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/emit_lean_adv.odin#L419-L424).

**Root cause**:
- `analyze_loop` only calls `slice_param_root(p, a)` (which only detects slice parameters, not `State_Read` or local arrays) and does not scan `lp.cond`.
- In `emit_lean_adv.odin`, `la_view_root(a)` only returns `Local_Ref.id` and returns `-1` for `State_Read`, never setting `sc.state = true`.
When a loop inside a `State_Update` procedure mutates `s` solely via `bump(s.arr[:])`, both `lp.mutates_state` and `sc_all.state` are `false`, so `la_emit_loop` omits `let mut s := s` and emits an illegal mutation of immutable `s`.

**Measured reproduction** (`.raven/neon-review/probes2.log`):
- `p_s8` (`for i in u32(0) ..< u32(2) { bump(s.arr[:]) }`): `raven-ir check` exit 0; `extract-lean` exit 0; Lean compilation fails with `PS8Check.lean:66:2: error: Variable 's' cannot be mutated. Only variables declared using 'let mut' can be mutated.`

**Action**: Extend both `analyze_loop` and `la_scan_args` / `la_scan_stmt_cb` to detect `State_Read`-rooted slice arguments (setting `mutates_state = true` / `sc.state = true`) as well as local-array-rooted slice arguments in `analyze_loop`.

---

### R8 [MEDIUM] `ir/eval.odin` ignores `ev.exact` on `Div`/`Rem` in measures, truncating >64-bit exact numerators

**Where**: [ir/eval.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/ir/eval.odin#L437-L448).

**Root cause**: Inside `spec.decreases` (`ev.exact == true`), `+`, `-`, and `*` produce exact `i128` values that can exceed `u64`/`i64` bounds. However, `eval_binary` for `.Div`/`.Rem` unconditionally calls `kernel_divrem`, which casts `a, b` to `u64`/`i64` and silently wraps values `>= 2^64`. Meanwhile, `emit_lean_adv.odin:783` (`raven_xdiv`) and `emit_quint.odin:766` (`div_trunc`) perform exact unbounded integer division.

**Measured reproduction** (`.raven/neon-review/probes4.log`):
- `p_s6c` (`spec.decreases((a + a + i * 2) / 2)` with `a = u64::MAX, i = 2`): IR evaluator (`lean-vectors`) expects `Measure_Not_Decreasing`; Lean returns `Except.ok 0`, causing the generated `#guard` to fail.

**Action**: Handle `if ev.exact` in `eval_binary` for `.Div`/`.Rem` using exact `i128` truncating division (checking `b == 0` -> `Div_By_Zero`, and signed `a == int_min(k) && b == -1` -> `Div_Overflow`, matching `raven_xdiv` / `raven_xrem`).

---

### R9 [MEDIUM/LOW] Additional correctness & robustness defects in Lean runtime, ITF/Driver, Codegen, and Docs

1. **Multi-library Lean runtime initialization ordering** ([lean-odin/runtime.c](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/lean-odin/runtime.c#L13-L21)): Each verified library has its own `pthread_once` that calls `lean_initialize()`, `RAVEN_MODULE(1)`, and `lean_io_mark_end_initialization()`. When a second verified library initializes later in the same process, `initialize_<B>(1)` runs after `lean_io_mark_end_initialization()` has already closed Lean's initialization phase (and concurrent initialization of two different libraries races on `lean_initialize()`).
   - *Action*: Document single-module-or-coordinated-init constraint explicitly, or use a shared runtime init hook / avoid calling `lean_io_mark_end_initialization()` from per-library initializers until all modules are initialized.
2. **One-way set equality in `check_set` and `value_equal(.Set)`** ([quint-odin/driver.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/quint-odin/driver.odin#L119-L138), [quint-odin/itf.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/quint-odin/itf.odin#L136-L140)): Both check only `len(a) == len(b)` and `∀ x ∈ a, x ∈ b`. That is sound only when `a` has no duplicates (guaranteed for decoded ITF `#set`, *not* guaranteed if `check_set` is used in `compare_impls` on two implementation slices where `a = [1, 1]` and `b = [1, 2]` would compare equal).
   - *Action*: Check both directions (`a ⊆ b` and `b ⊆ a`), or verify `a` has no duplicates.
3. **Unchecked type assertion & skipped leak check on failure in `contract.odin`/`driver.odin`** ([quint-odin/contract.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/quint-odin/contract.odin#L58-L63), [quint-odin/contract.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/quint-odin/contract.odin#L178-L191), [quint-odin/driver.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/quint-odin/driver.odin#L320-L327)):
   - `contract_step` does `row := tr.states[i].(Record)` without checking `ok` (unlike `driver.odin:189`).
   - Both `run_cli` and `contract_cli` return `1` on trace failure *before* inspecting `track.allocation_map` / `track.bad_free_array`, hiding memory leaks on error paths.
   - *Action*: Guard `tr.states[i].(Record)` in `contract.odin` and run the `Tracking_Allocator` check before returning `1` on trace failure.
4. **`quint-odin/codegen.py` concurrency & `Action` name collision** ([quint-odin/codegen.py](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/quint-odin/codegen.py#L71-L83), [quint-odin/codegen.py](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/quint-odin/codegen.py#L325-L328)):
   - Writes typechecker output to fixed `.raven/{base}.typechecked.json`, which races if two manifests sharing a spec basename run concurrently.
   - Reserves `Expected`, `Rec_N`, `Tuple_N`, but not `Action`: a Quint spec with `typedef Action = ...` and manifest `action: {"vars": [...]}` emits `Action` twice.
   - *Action*: Use a per-invocation temp file under `.raven/` and reject user typedef `Action` when `action` uses `vars`.
5. **Broken documentation link & `verify` scope note** ([README.md](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/README.md), [cli/main.odin](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/cli/main.odin#L48-L62)):
   - `README.md:352` links to `impl-plans/integration.md` (does not exist; update to `impl-plans/evidence.md`).
   - `roadmap.md:321` specifies wiring Stage 1–9 gates into both `mise run verify` and `mise run test`, whereas `cli/main.odin` keeps `verify` at Stage 1 only (reconcile the doc or expand `verify`).

*(Note on `#by_ptr` scalars: we also probed `read_after_write(&x, x)` with `#by_ptr r: u32` at both `-o:none` and `-o:speed` on darwin arm64 (`probes2.log`). Native Odin printed `caller=1` in both modes, matching IR/Quint/Lean; however, `ir/borrow.odin:693` only tracks `.Slice`/`.Struct`/`.Array` in `add_value_item` and relies on Odin passing `#by_ptr` scalars by value on this ABI. Explicitly including `callee.param_modes[i] == .Shared_Ptr` in `add_value_item` would make `#by_ptr` aliasing rejection ABI-independent.)*

---

## 3. Test & Coverage Gaps

1. **No adversarial regression suite for `ir/emit_lean_adv.odin` or advanced `ir/emit_quint.odin`**:
   - `tests/adversarial/lean` and `tests/adversarial/quint` exercise only the core fragment (`emit_lean.odin`, core `emit_quint.odin`). `tests/adversarial/advanced` tests only the frontend and `ir/eval.odin` (explicitly noting emitters were not covered). This blind spot directly allowed R1, R2, R4, R5, R7, and R8 to ship undetected.
   - *Action*: Add advanced emitter fixtures (checking Native Odin == IR eval == Quint == Lean) covering: scoped-borrow slice writes, `Borrow_Call.state` on slice elements, nested `xs[i].field[:]`, `return` with active scoped borrow, out-of-order struct literals, trapping/wrapping loop invariants (with and without `--check-invariants`), post-exit measure faults, exact widening casts & `>64`-bit exact division in measures, `State`-rooted slice writes in loops, and `emit_lean_adv` name hygiene (`x_N` collisions, module-name params, non-ASCII locals).
2. **Missing bridge audit negative tests**:
   - `tests/adversarial/bridge` and `tests/lean_negative` do not test `@[export] unsafe def` or a `Main.lean` importing an `@[implemented_by]`/`.olean` helper via `LEAN_PATH`.
   - *Action*: Add both negative fixtures to `tests/stage4_lean_abi.py` and `tests/adversarial/bridge/run.py`.
3. **Template source-drift check omits `.lean` files** ([tests/template_checkout.py](https://github.com/tacogips/raven/blob/111b500e84aa6629661d85524299625d313fa2a8/tests/template_checkout.py#L15)):
   - `check_sources` checks only `{".py", ".odin", ".c"}`, so drift in `lean-odin/Audit.lean` between Raven and `ign-template/odin-v1` is not caught by `check_sources`.
   - *Action*: Include `".lean"` in the checked suffix set.
4. **No single clean end-to-end `mise run test` record in `impl-plans/evidence.md`**:
   - `impl-plans/evidence.md:3-4` explicitly notes its table comes from separate integration runs, not one clean CI run after all merges. Once R1–R9 are fixed, record a single clean `mise run test` run with exit code and log.
5. **Unmeasured optimization & platform matrix**:
   - All native comparisons run `-o:none` (or default `-o:minimal`) on macOS arm64; `-o:speed`, Linux ELF (`-Wl,-Bsymbolic`), and Windows CLI paths remain unmeasured.

---

## 4. Verification Evidence (This Review)

All commands ran in the foreground from the repository root with zero edits to implementation files.

| Check | Exit | Complete Log / Output | Key Result |
|---|---:|---|---|
| `diff -rq .claude/skills .codex/skills` | 0 | stdout (`SKILLS_IDENTICAL`) | Skills byte-identical |
| Disallowed script scan (`*.sh`, `*.mjs`, `*.js`, `*.ts`, `*.pl`) | 0 | stdout (empty) | Zero disallowed script files |
| Soundness probes round 1 (S1a/b/c, S2, S3, S4, S5a/b/c, S7, S8, S9 — Native + Quint) | 0 | `.raven/neon-review/probes.log` | Reproduced R1 (`p_s1a/b/c`), R4 (`p_s5a`, `p_s5bc`), R6 (`p_s7`); confirmed `backend_gate` catches direct S4 |
| Soundness probes round 2 (Lean 4.36 + S2b `-o:none`/`-o:speed` + S3b + S5d + S10/S10b) | 0 | `.raven/neon-review/probes2.log` | Reproduced R2 (`p_s3b`), R3 (`UnsafeProbe.lean`, `s10_build/Main.lean`), R4 (`p_s5d`), R7 (`p_s8`) |
| Soundness probes round 3 (Lean `#eval`s + S9b/c + S4+S1a + all checked-in freshness checks) | 0 | `.raven/neon-review/probes3.log` | Confirmed Lean silent drops on R1/R2, R5 (`p_s9b/c`), R1+S4 bypass (`p_s4_s1a`); all 9 checked-in Quint/Lean/codegen freshness checks passed (`exit 0`) |
| `bin/raven-quint check-codegen` on `tab_focus`, `bounded_layout`, `gate_controller` replay adapters | 0 | tool log (3× `codegen: 2 files up to date`) | All 3 replay adapters fresh |
| Soundness probes round 4 (S6c exact `Div`, S9d F3 silent shadowing, S10c `@[export] unsafe def`) | 0 | `.raven/neon-review/probes4.log` | Reproduced R8 (`p_s6c` IR vs Lean mismatch), R5 (`p_s9d` silent `x_3` shadowing), R3 (`UnsafeExport.lean` passed axiom audit) |
