# Advanced stage 10: fixed arrays, slices, nested updates, indexing

Scope: Odin frontend, IR, JSON and evaluator only. No Quint or Lean emitter was touched
(the coordinator adds them in the main checkout). The native corpus `tests/parity_native`
is unchanged; packages 01 and 02 are read through the real `core:odin/parser`.

## Result

| Gate | Command (from the worktree root) | Result |
| :--- | :--- | :--- |
| Stage 10 gate | `mise exec -- bash tests/adv_stage10.sh` | PASS: 15 unit tests, 3 golden snapshots, 7 invalid files / 38 exact diagnostics, mutants |
| Stage 6 regression | `mise exec -- bash tests/stage6_ir.sh` | PASS: 22 unit tests, 10 snapshots identical, 23 invalid files / 63 diagnostics |
| Native corpus | `mise exec -- bash tests/parity_native/run.sh` | PASS (unchanged) |

`mise run test` was not run (this copy only has the stage 6 dependencies).

## What the IR gained (all additive)

* `Options.fragment` (`.Core` default, `.Advanced`); `bin/raven-ir ... --fragment=core|advanced`.
  `Module.fragment` records it; JSON adds `"fragment": "advanced"` only for advanced modules,
  so every Stage 6-9 snapshot is byte-identical.
* Types: `Array{elem,array_len}` (1..256) and `Slice{elem}`; `type_string` prints `[N]T` / `[]T`.
* Expressions: `Index_Read{base,index,guards={Index_Bounds}}`, `Slice_Expr{base,low,high,guards={Slice_Bounds}}`
  (nil bound = default `0` / `len`), `Len_Expr{operand,guards={Len_Range}}` (from `K(len(x))` / `cast(K)len(x)`),
  `Array_Lit{elems}` (always exactly N elements; `{}` and omitted tail are zero-filled).
* Places: `Place.path` is now `[]Place_Step` (`Field` or `Index{index,guards,span}`). In JSON a field step is
  still a string; an index step is an object. A field-only path serializes exactly as before.
* Statements: `Call_Stmt` (pure proc without result; effect only through a mutable slice) and
  `For_Loop_Stmt{cond,body,invariants,decreases,bound}`.
* `Guards` widened to `bit_set[Guard;u16]` (+ `Index_Bounds`, `Slice_Bounds`, `Len_Range`).
* `Fault_Kind` + `Index_OOB`, `Slice_OOB`, `Len_Overflow`, `Measure_Negative`, `Measure_Not_Decreasing`, `Bound_Exceeded`.
* `Diag_Code` + `E_ARRAY_LEN`, `E_SLICE_FIELD`, `E_SLICE_ESCAPE`, `E_BORROW_UNINIT`, `E_ALIAS_OVERLAP`,
  `E_SPEC_PLACEMENT`, `E_SPEC_INVALID`, `E_LOOP_UNBOUNDED`, `E_LOOP_NO_TERMINATION` (inserted before `E_INTERNAL`).
* `Obligation_Kind` + `Index_In_Bounds` (reads and write places), `Slice_In_Bounds`, `Len_In_Range`.
* `Local.mutates`: a slice parameter that is written through, directly or by passing it to a callee that does
  (fixed point, JSON `"mutates": true`). Needed by the extractors for write-back.

## Source rules (advanced fragment)

* `[N]T`: `N` is a constant in 1..256 (`E_ARRAY_LEN`, also for `[?]T`). Arrays are values: copy on assignment,
  argument passing, return and `x := y`. Array aliases (`Row :: [3]u8`) are accepted.
* `[]T`: parameter only (`E_SLICE_FIELD` as field/element, `E_SLICE_ESCAPE` as result or view of a temporary,
  `E_BORROW_UNINIT` for `s: []T`, `E_SLICE` for slice locals and for reassigning a slice or writing through
  anything but a slice parameter). Slice locals are rejected on purpose: a stored view could observe later writes
  to its owner, which the extractors cannot model before stage 13's borrow checking.
* A call that passes a mutable slice together with another slice is `E_ALIAS_OVERLAP`. A slice rooted at the
  state may not be passed to a state-update call (`E_STATE_ALIAS`).
* Bare `len(x)` is `E_PLATFORM_INT`; `u32(len(x))`, `i64(len(x))`, ... are the supported forms.
* Index operands are fixed-width integers; an untyped literal becomes `u32`. `a[i] op= v` binds a non-trivial
  index to a temporary (`_idx`) so it and its guard are evaluated once.
* `a == b` on arrays or slices is `E_TYPE_MISMATCH`. `#by_ptr` is accepted on a value parameter (read-only, same
  as a copy). The only import is exactly `import "raven:spec"` (`E_IMPORT` otherwise, also for an alias).
* Loops (needed by package 02, minimal stage 11 subset): `for cond { spec.decreases(m) ... }` and/or
  `spec.bound(K)` as leading statements; `spec.invariant(b)` is recorded, not evaluated. `for i in lo..<hi`
  desugars to `i := lo; hi' := hi; for i < hi' { body; i += 1 }` with measure `hi' - i`; both bounds need one
  fixed-width type (`E_PLATFORM_INT` for two untyped constants). Rejected: `for {}` (`E_LOOP_UNBOUNDED`), no
  measure and no bound (`E_LOOP_NO_TERMINATION`), C-style loops and `..=` (`E_LOOP`), `break`/`continue`
  (`E_BRANCH`), `spec.*` elsewhere (`E_SPEC_PLACEMENT`), duplicate or ill-typed annotations (`E_SPEC_INVALID`).

## Evaluator semantics (reference for the emitters)

* `Value` gained `elems`. `clone_value` copies arrays deeply but keeps a slice a *view*: a slice shares the
  storage it was cut from, so a write through a slice parameter is visible to the owner (write-back).
* `Index_Read`/place index: `Index_OOB` unless `0 <= i < len`. `Slice_Expr`: `Slice_OOB` unless
  `0 <= lo <= hi <= len`. `Len_Expr`: `Len_Overflow` when `len > max(K)`.
* A faulting state-update call leaves the caller's state untouched (existing rule, now also for array writes).
  A faulting call of a *pure* proc that already wrote through a slice parameter does not roll the caller's array
  back (rollback is stage 13).
* Loop step: `cond` false ends it; with a bound `iter == K` while `cond` holds is `Bound_Exceeded`; the measure
  is evaluated before the body (`Measure_Negative` if signed and `< 0`) and after it
  (`Measure_Not_Decreasing` unless strictly smaller); a `return` in the body leaves the procedure.

## Tests

* `ir/adv_tests/stage10_test.odin` (run with `-collection:raven=tests/parity_native -collection:advc=tests/adv_corpus`):
  documented vectors of corpus 01 and 02, 3000-vector differentials against the natively compiled packages,
  write-back through a view, rollback on every fault, nested copies, boundaries (`i = -1, 0, N-1, N`;
  slices `[0:0] [N:N] [0:N] [lo>hi] [hi>N]`; `len` of 255 vs 256 elements into `u8`), loop faults
  (`Bound_Exceeded`, `Measure_Not_Decreasing`, `Measure_Negative`), obligation counts, JSON determinism,
  load/destroy leak check.
* Positive corpus: `tests/adv_corpus/stage10/valid/arrays` (native Odin, checked by `odin check`).
* Negative corpus: `tests/adv_corpus/stage10/invalid/*.odin` with `// expect: CODE line:col` headers; the script
  also asserts what the real compiler says about each file. The core fragment still rejects the stage 10
  sources with its old codes.
* Mutants (on copies; `tests/parity_native` is never edited): moving a `totals` index changes the IR,
  `[?]` length, bare `len` and a loop without a measure are rejected with the exact code.
* Snapshots: `tests/adv_corpus/stage10/golden/*.json` (`ADV_UPDATE=1` rewrites them).

## Known limits and notes for the emitters

* Native Odin rejects a partial array literal (`[4]u8{1, 2}`); the lowering still zero-fills it as planned, but
  the CLI runs `odin check` first, so such a source never reaches the IR through `raven-ir`.
* Native Odin wraps on overflow while `@(raven_checked)` procedures fault; vectors that overflow are therefore
  compared against the model, not the native binary (the same split as `tests/parity_native/reference.py`).
* `Static_Range` loop bounds, `Loop_State` analysis and recursion are stage 11; stage 10 only evaluates loops.
* Files: `ir/types.odin`, `ir/frontend.odin`, `ir/lower.odin`, `ir/advanced.odin` (new), `ir/checks.odin`,
  `ir/eval.odin`, `ir/json.odin`, `ir/cmd/main.odin`, `bin/raven-ir`, `ir/adv_tests/`, `tests/adv_stage10.sh`,
  `tests/adv_corpus/stage10/`.
