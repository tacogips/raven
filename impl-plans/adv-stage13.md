# Advanced stage 13: references, lvalues, sound disjointness and borrowed write-back

Scope: Odin frontend, IR, JSON and evaluator only. No Quint or Lean emitter was touched (the coordinator adds them in
the main checkout). `tests/parity_native` is unchanged; packages 08, 09 and 10 are read through the real
`core:odin/parser`.

## Result

| Gate | Command (from the worktree root) | Result |
| :--- | :--- | :--- |
| Stage 13 gate | `mise exec -- bash tests/adv_stage13.sh` | PASS: 58 unit tests (stages 10-13), 4 golden snapshots (08, 09, 10, `stage13/valid/borrows`), 5 invalid files / 31 exact diagnostics, source mutants |
| Stage 12 regression | `mise exec -- bash tests/adv_stage12.sh` | PASS (goldens unchanged) |
| Stage 11 regression | `mise exec -- bash tests/adv_stage11.sh` | PASS (goldens unchanged) |
| Stage 10 regression | `mise exec -- bash tests/adv_stage10.sh` | PASS (goldens unchanged) |
| Stage 6 regression | `mise exec -- bash tests/stage6_ir.sh` | PASS |
| Native corpus | `mise exec -- bash tests/parity_native/run.sh` | PASS (unchanged) |

All commands ran in the foreground and exited 0; their output is in the session transcript (the stage script itself keeps
its unit log under `.raven/adv13.*`, removed on exit). `mise run test` was not run (this copy only has the stage 6
dependencies). New code: `ir/borrow.odin` (disjointness and the write-back pass), `ir/borrow_lower.odin` (lowering of
borrows), `ir/adv_tests/stage13_test.odin`, `tests/adv_stage13.sh`, `tests/adv_corpus/stage13/`. Edited:
`types.odin`, `frontend.odin`, `lower.odin`, `advanced.odin`, `advanced_loops.odin`, `mono.odin`, `checks.odin`,
`eval.odin`, `json.odin`.

## Model (Aeneas-style borrows, no pointers in the IR)

* A `^T` parameter that is not the leading `^State` is a **mutable borrow parameter** (`Param_Mode.Mut_Ptr`). In the IR it is
  an ordinary local of type `T`; its final value is returned to the caller. `#by_ptr` is `Shared_Ptr` (read-only, value
  semantics), slices are `Shared_Slice`/`Mut_Slice`, everything else `Value`. `Proc_Decl.param_modes` lists the modes.
* **Borrowing call** `f(&place, &place2, x)` is `Borrow_Call{callee, args, has_state, state, dest}`. Each argument is
  either a value or `is_borrow` with a `Place` (root `State` or `Local`, steps of fields and indices). The callee runs on
  copies; on success the final values are written back to the places; on a fault nothing is written (the whole
  `call_proc` is atomic). `^State` callees keep `has_state`/`state` (a sub-place of the state, e.g. `s.tasks` for the
  generic `table_push`).
* **Scoped borrow** `p := &place` becomes a local copy `p` of the place, the index expressions of the place frozen into
  `_idx` locals at the borrow, and `Proc_Decl.borrows` (`Borrow_Info{local, source, span, writes}`). A post-lowering pass
  inserts `Borrow_Writeback{local, target}` at every point where the borrow ends: after its last use when the place is
  accessed again, before `return`, before `break`/`continue` that leave its scope, and at the end of its block.
  Write-backs are last-created-first. A borrow that is only read emits none (`writes` false). A borrow of a part of a
  borrow (`slot := &t.slots[i]`) writes into `t`, and `t` into the state.
* Evaluator: `call_proc_borrows` returns the final values of the pointer parameters (for pure procedures with `^T`
  parameters); `exec_stmt` handles both new nodes; faults inside a borrow scope discard the scope with the call.

## Disjointness (`ir/borrow.odin`)

Paths are `Bpath{root (state | local), steps Field | Index_Const | Index_Expr | Slice_Range}`. `paths_disjoint` is
sound: it answers "disjoint" only when it can prove it, from

* different roots (the state, locals, pointer parameters and slice parameters are pairwise disjoint on entry: the
  **entry assumption**, which is what Odin's own `^T` semantics give a caller that passes distinct objects),
* different fields, constant indices that differ, constant ranges that do not overlap, `[:m]`/`[m:]` splits,
* **facts** of dominating conditions over locals that are never assigned: `i != j`, `i < j`, `i <= j` (and mirrored
  forms, `&&` in the true branch, `||` in the false branch, `if c { return }` for the rest of the block), and the
  frozen-index alias (`_idx` equals the expression it froze).

Everything else is rejected, never guessed: `E_ALIAS_OVERLAP` (arguments of one call overlap or are not provably
disjoint), `E_BORROW_CONFLICT` (a borrowed place, or a part of it, is accessed while the borrow is still used afterwards,
in the same statement, or through a live child borrow; compound statements count as a whole).

## Fail-closed cases

| Code | Where |
| :--- | :--- |
| `E_ALIAS_OVERLAP` | two arguments of a call that may overlap (same place, `i`/`j` without a proving guard, overlapping ranges, stale guards after reassignment, a borrow and a slice of the same array) |
| `E_BORROW_CONFLICT` | the borrowed place is read or written while the borrow is live; two live borrows of one place; access through the parent while a child borrow is live |
| `E_BORROW_REBIND` | `p = &x`, `p += 1`: a borrow name is never reassigned |
| `E_BORROW_ALIAS` | `q := p`, `a == b`, a bare pointer in an expression: a borrow cannot be copied or compared |
| `E_BORROW_ESCAPE` | `return &x`, a `^T` result |
| `E_RAW_POINTER` | `^^T`, `^[]T`, `[^]T`, `rawptr`, pointer locals without `&place`, borrowed slices |
| `E_STATE_CALL_POSITION` | a borrowing call used inside an expression (the unchanged stage 12 diagnostic for update calls) |
| unchanged | `E_STATE_ESCAPE`, `E_MULTI_POINTER`, `E_ADDRESS_OF`, ... stay as they were in the core fragment, which still rejects every pointer parameter (corpus 08/09/10 are checked against it) |

Not supported (fails closed): borrows of slices as locals (`s := xs[a:b]` held across statements), pointers stored in
structs (`E_POINTER_FIELD`), borrows that cross a call boundary other than as arguments, `p^` of a state parameter other
than the leading one.

## For the emitters

* Reading: `Proc_Decl.param_modes` (JSON `param_modes`, only for procedures with a `Mut_Ptr` parameter, so every earlier
  snapshot is byte-identical), `Proc_Decl.borrows` (JSON `borrows`, only when non-empty), statements `borrow_call` and
  `borrow_writeback`.
* A pure procedure with `Mut_Ptr` parameters is a function from `(values, pointee values)` to `(result, new pointee
  values)`; the update of a `Borrow_Call` is `let (r, a', b') = f(a, b) in write a' b'`, all-or-nothing.
* `Borrow_Writeback{local, target}` copies the local back into `target` (a `Place`); the `Update_Call` form of stage 12 is
  used when the callee has only the state parameter.
* Disjointness is already proved by the pass; the emitters may assume the places of one `Borrow_Call` are disjoint and no
  borrow aliases the state except through its own place.
* Naming: reserved local names `_idx`, `_call`, `_par` (frozen indices, hoisted call results, parameter temps).

## Tests

* `ir/adv_tests/stage13_test.odin`: borrow structure of 08/09/10 (modes, node counts, LIFO write-back order, JSON keys
  and determinism); documented vectors; IR vs native differentials over 3000/2500/700x14/1500 random cases for 08, 09,
  10 and the stage 13 corpus (faults compared by kind and with an unchanged state); atomic rollback, write-back on every
  exit (`break`, `continue`, early `return`, block end), sibling and nested borrows; inline accept and reject tables
  for disjointness; borrow statement rules with exact positions; source mutants of 08/09/10 that must be rejected or
  killed by the vectors; no leaks.
* `tests/adv_corpus/stage13/valid/borrows` (25 procedures), `invalid/{alias_calls,borrow_scopes,borrow_syntax,
  call_positions,nested_borrows}.odin` (31 exact `// expect:` diagnostics; all valid Odin to the real compiler).

## Surprises

* **A soundness hole found late:** a nested borrow (`t := &s.tables[g]; slot := &t.slots[i]`) did not keep `t`'s place
  borrowed while only `slot` was live, so an access to `s.tables[g]` was accepted and `t` was written back before `slot`.
  `settle_accesses` now treats a borrow as in use while any live descendant is used, and writes dependents back first
  (regression: `invalid/nested_borrows.odin`).
* `#by_ptr` parameters would have changed three older golden snapshots; `param_modes` is therefore emitted only when a
  `Mut_Ptr` parameter exists (a read-only `#by_ptr` is plain value semantics).
* The checks of `swap_u32(&s.arr[i], &s.arr[j])` need the `i != j` guard; `j`/`j + 1` is not provable and is rejected
  (the guard facts only deal with variables, not arithmetic).
