# Advanced fragment: resolution of the adversarial findings F1-F11

Source: `impl-plans/fable-advanced.md`. Scope: frontend, IR, JSON, evaluator. No emitter, no native program and no
existing test changed. Every finding either agrees with native Odin now or is rejected by the frontend (fail closed).

## Verification

| Command | Result |
|---|---|
| `mise exec -- python3 -I tests/adversarial/advanced/run.py` | 26 pass, 0 defect, 0 broken, exit 0 (log `.raven/fable-advanced.39ival6l/run.log`) |
| `mise exec -- bash tests/stage6_ir.sh` | exit 0 (`stage 6 ok`) |
| `mise exec -- bash tests/adv_stage10.sh` .. `adv_stage14.sh` | each exit 0 (`adv stage NN ok`); golden IR snapshots identical |

`mise run test` was not run (this copy only has the stage 6 dependencies).

## Changes

| ID | Resolution | Where |
|---|---|---|
| F1 | A range loop whose non-constant upper bound reads something the body can change (assigned local, state, slice passed to a call, borrow opened in the body, call destination) is rejected with `E_LOOP`. Bounds the body cannot change, `len(x)` and constants keep the single evaluation, so the frozen `_hi` and the derived measure are exact. | `ir/advanced.odin` `range_bound_stable`, `lower_range` |
| F2 | `Assign` resolves the target place (index expressions, bounds) before evaluating the value, as Odin does. | `ir/eval.odin` `exec_stmt` |
| F3 | `place op= rhs` with an indexed place and a call in `rhs` binds `rhs` to a temporary `_rhs` first, then loads the place. Programs without such a call lower exactly as before. | `ir/lower.odin` compound assignment |
| F4 | `Struct_Lit.order` records the source evaluation order (nil when it is the declaration order); the evaluator follows it and the JSON carries `"order"` only when it differs. | `types.odin`, `lower.odin`, `eval.odin`, `json.odin` |
| F5 | A call that passes a slice rooted at a local to a procedure that writes through it counts as a write of that local, so a scoped borrow gets its `Borrow_Writeback`. | `ir/borrow.odin` `mark_slice_writes` |
| F6 | The destination of an `Update_Call` / `Borrow_Call` is an access of that local (it ends or conflicts with a live borrow, like an assignment). The program is now rejected with `E_BORROW_CONFLICT` (or the borrow ends early). | `ir/borrow.odin` `collect_dest_path` |
| F7 | The source local of every writing scoped borrow is marked assigned before facts are used, so `i != j` is no longer trusted after `q := &i; q^ = j`. The aliasing call is rejected with `E_ALIAS_OVERLAP`. | `ir/borrow.odin` `check_borrows` |
| F8 | An aggregate (struct/array) read from storage followed by an operand that calls a slice-writing procedure is rejected (`E_ALIAS_OVERLAP`) in call arguments, struct literals and array literals: the copy time depends on the ABI. Fresh temporaries are exempt. | `ir/borrow.odin` `check_aggregate_order` |
| F9 | Invariants are always evaluated each iteration (faults count); only the truth check needs `check_invariants`. | `ir/eval.odin` `exec_loop` |
| F10 | A fault of the measure in the state after the last iteration is ignored; the next iteration re-evaluates it where the loop condition holds. `Measure_Not_Decreasing` is still reported whenever the measure is evaluable. | `ir/eval.odin` `exec_loop` |
| F11 | Invariants are evaluated in program arithmetic (`Interp.native`: wrapping, `Checked` operations wrap, Odin's own division/index faults). Measures stay exact. | `ir/eval.odin` `eval_invariant` |

## Notes for the coordinator

- JSON: new optional `"order"` array on `struct` expressions. Emitters must evaluate struct fields in that order when it
  is present (only matters when a field value has an effect).
- Evaluator semantics changed deliberately for F2, F9, F10, F11 (see the loop semantics comment in `eval.odin`).
- Not covered: the Quint and Lean emitters, `-o:speed`, platforms other than darwin arm64.
