# Advanced stage 14: unified parity corpus, frontend / IR side

Scope: the real Odin frontend (`core:odin/parser`), the IR, its JSON and the evaluator, on the ten native packages
of `tests/parity_native`, plus the 38 negative cases of `advanced.md` 7.3. The Quint and Lean emitters, TLC and
the proof audit are the coordinator's part; this stage prepares the inputs they consume. The native programs and
`reference.py` are unchanged.

Gate: `mise exec -- bash tests/adv_stage14.sh` (last run: exit 0). Stages 10, 11, 12, 13 and 6 scripts were rerun
after the one frontend change below and pass; `tests/parity_native/run.sh` passes (it runs first in the stage 14
gate). `mise run test` was not run (this copy only has the stage 6 dependencies).

## What is compared

| Oracle | Source |
|---|---|
| Native Odin | `tests/parity_native/runners/NN_*` stdout (built by `run.sh` with runtime checks on) |
| Independent model | `reference.py NN` (big-int models, `math.gcd`, list slicing; not a transliteration of the Odin) |
| IR evaluator | `ir/adv_tests/stage14_test.odin`: replays the runner's exact vector sequence through `call_proc_with` and prints the runner's line format to `.raven/adv14/NN_name.ir` |

The gate diffs the evaluator output against both the model and the native stdout, byte for byte: 125 in-domain
vector lines over the ten packages (6, 7, 19, 20, 15, 7, 15, 12, 9, 15).

Out-of-domain vectors: 18 (`reference.py NN --faults`: 3, 2, 0, 2, 2, 0, 1, 2, 2, 4). The evaluator runs every one,
asserts the `Fault_Kind` and that the state is unchanged afterwards (atomic rollback, borrowed write-back
included), and writes `FAULT <id> <Kind>` lines that the gate diffs against the model's list. This includes the
model-only faults that native Odin does not trap (`Overflow` of i16 and u32 totals, `Measure_Not_Decreasing`,
`Bound_Exceeded` for loops and both recursion kinds, and the `Overflow` of `sched_run`).

Whole-domain sweeps against small oracles written from the specification (not from the Odin text):

- Euclid with step count on a 25 x 25 grid including the extremes: `gcd_unbounded` is total and exact; `gcd_u32`
  gives `Bound_Exceeded` exactly when Euclid needs more than 32 steps. `is_even/odd_u16` for 0..40: parity up to 16,
  `Bound_Exceeded` above.
- 150 random `[8]u32` arrays: `count_above`, `first_gt`, `sum_until`. 100 random strictly increasing arrays: every
  target of `bsearch_u32`, steps 1..12 plus step 0 of `strided_sum`, and the tight-bound search for all targets
  (trip count > 2 is `Bound_Exceeded`).
- `grid_get` for r in 0..3, c in 0..4; `window_sum` for every lo, hi in 0..8; `clamp_u32`/`clamp_i16`; all
  `total_i16`/`total_u32` triples of seven values with exact-sum overflow predicates.
- State procedures: `swap_guarded` for every i, j in 0..5, `add_halves` for mid 0..6, `bump_or_abort` for i in 0..5
  and six limits, `sched_run` for seven policies and idx 0..5 (whole state compared).

## Negative corpus (38)

`tests/adv_corpus/stage14/negative/neg_*.odin` plus `MANIFEST` (the file-to-code table of `advanced.md` 7.3). Each
file ends with `// expect: CODE line:col` (and `// odin-check: fails` when real Odin rejects it too). The gate
requires exactly 38 files, header code equal to the manifest, the real Odin verdict equal to the header, exactly one
diagnostic (no cascade), the exact position, and a non-empty message. Eight repaired mutants must be accepted and a
valid twin using every construct family must be accepted, so each case fails for its stated reason only.

36 cases are rejected by the frontend with the exact code of the table. The other two,
`neg_quint_loop_no_bound` and `neg_quint_rec_no_bound`, are valid for the IR (`E_QUINT_REQUIRES_BOUND` is reserved
for the Quint emitter): the gate asserts the IR carries `decreases` and no `bound`, which is the condition the
emitter must reject. **Coordinator:** `raven-ir extract-quint` must fail closed with `E_QUINT_REQUIRES_BOUND` on
these two files (and on `06_recursion_unbounded`), and must succeed on 03/04/05 where the bounds are explicit.

Cases that needed a sharper input than the table's wording, same code:

- `neg_array_nonconst_len` uses a local variable as the length (`n: u32 = 4; a: [n]u32`). A parameter or local in a
  type position previously reported `E_UNKNOWN_IDENT`; see the frontend change.
- `neg_generic_bad_arg` passes `f32` parameters (`f32(1)` conversions are `E_UNKNOWN_CALL`, floats are `E_FLOAT`
  at the type). A second, valid instantiation keeps `E_GENERIC_UNINSTANTIATED` from cascading.
- `neg_alias_mut_shared` uses `mix(&s.a, s^)` (a mutable place and a `#by_ptr` copy of its parent).

## Frontend change (one, additive)

`ir/frontend.odin`, `resolve_array_type`: the length of an array type written in a local declaration inside a
procedure body is lowered in the procedure scope (as `spec.bound` already is), so a local variable gives
`E_NOT_CONST` instead of `E_UNKNOWN_IDENT`. Struct fields, parameters, results and generic arguments still use
the constant-only scope. No golden snapshot changed.

## Emitter inputs

Unchanged from stages 10 to 13 (`impl-plans/adv-stage10.md` .. `adv-stage13.md`). Per package golden IR snapshots
are in `tests/adv_corpus/stage1{0,1,2,3}/golden`; `.raven/adv14/NN_name.{ir,faults}` are the expected line outputs
an emitter-side harness should reproduce for Quint and Lean (same format as the native runners).

## Not done here

Quint typecheck/TLC, Lean proofs and kernel audit, the four-oracle runner with Quint and Lean, re-extracted mutant
killing by those backends, `mise.toml` wiring and `tests/parity_corpus/` relocation: coordinator, main checkout.
