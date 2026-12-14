# Advanced stage 11: loops, early exits, bounds, measures, invariants, recursion

Scope: Odin frontend, IR, JSON and evaluator only. No Quint or Lean emitter was touched (the
coordinator adds them in the main checkout). `tests/parity_native` is unchanged; packages 03-06 are read
through the real `core:odin/parser`.

## Result

| Gate | Command (from the worktree root) | Result |
| :--- | :--- | :--- |
| Stage 11 gate | `mise exec -- bash tests/adv_stage11.sh` | PASS: 29 unit tests (stage 10 + 11), 5 golden snapshots, 4 invalid files / 21 exact diagnostics, `bounds`, source mutants |
| Stage 10 regression | `mise exec -- bash tests/adv_stage10.sh` | PASS (goldens regenerated, see below) |
| Stage 6 regression | `mise exec -- bash tests/stage6_ir.sh` | PASS: 10 snapshots identical, 23 invalid files / 63 diagnostics |
| Native corpus | `mise exec -- bash tests/parity_native/run.sh` | PASS (unchanged) |

`mise run test` was not run (this copy only has the stage 6 dependencies).

## What the IR gained (all additive)

* `Break_Stmt`, `Continue_Stmt` (unlabeled). `For_Loop_Stmt` gained `post` (runs after every iteration not left by
  `break`/`return`, also after `continue`; a range loop's `i += 1` lives there) and the explicit loop state:
  `state_locals` (outer locals assigned in body/post, sorted), `mut_borrows` (slice parameters written through, directly
  or by a callee), `mutates_state`, `has_break` (targets this loop), `has_return`. Computed by `analyze_loops`.
* `Loop_Bound_Kind.Static_Range`: `for i in lo..<hi` with constant bounds carries its exact trip count (0 allowed), so it
  never needs `spec.bound`. An explicit `spec.bound(K)` wins when both are present.
* `Proc_Decl`: `is_recursive`, `scc_id` (Tarjan, numbered by first procedure), `decreases`, `rec_bound`, `spec_span`.
* `Fault_Kind.Invariant_Violation`; `Diag_Code` + `E_RECURSION_NO_MEASURE`, `E_BRANCH_LABEL`, and the reserved
  `E_QUINT_REQUIRES_BOUND`, `E_QUINT_BOUND_TOO_LARGE` (never produced here; for the Quint emitter).
* `find_bound_gaps(m)` and `raven-ir bounds --fragment=advanced PATH`: every dynamic loop (no `spec.bound`, no constant range)
  and every recursive procedure without `spec.bound`. Corpus 03/04/05: none; 06: exactly `gcd_unbounded`. A backend that
  cannot prove termination (Quint) must refuse these with `E_QUINT_REQUIRES_BOUND`.
* `Eval_Options{check_invariants}` and `call_proc_with`. `call_proc` is unchanged.
* `max(T)` / `min(T)` with a fixed-width integer type lower to a typed literal (corpus 03 uses `max(u32)`).
* JSON (advanced modules only): loops add `static_trips` (or `bound`), `post`, `state_locals`, `mut_borrows`,
  `mutates_state`, `has_break`, `has_return`; `break` / `continue` statements; recursive procs add `recursive`, `scc`,
  `decreases`, `bound`.

## Semantics (reference for the emitters)

* **Measures are exact integers.** `decreases` and `invariant` expressions are evaluated with `+ - * -x` as mathematical
  integer operations (no wrap, no `Overflow`). This is needed by corpus 04: `strided_sum(step = max(u32))` ends with
  `i = 4294967295`, and `8 - i` must still be a decreasing measure (negative), not an overflow. Measures and invariants may
  not call procedures (`E_SPEC_INVALID`). Lean must use `Int` arithmetic on the converted values; Quint plain integers.
* **Loop step:** `cond` false ends the loop; `iter == bound` while `cond` holds is `Bound_Exceeded`;
  `m_cur < 0` is `Measure_Negative` (any integer type, because the measure is exact: `8 - i` is negative once `i > 8` while the
  loop continues); with `check_invariants`, a false invariant is `Invariant_Violation` (checked after the measure, as
  the first thing the body does, which is where native Odin checks it); the body runs; `break` leaves the loop with no post
  and no measure check; `continue` goes on with `post`; then `m_next < m_cur` is required (`Measure_Not_Decreasing`).
  A `return` in the body leaves the procedure. Faults are located at the loop (or at the invariant).
* **Recursion:** every activation of a recursive procedure evaluates its measure (`Measure_Negative` if `< 0`). Inside one
  recursive group (SCC), the call site checks `m_callee < m_caller` (`Measure_Not_Decreasing`), then, with `spec.bound(D)`, that
  fewer than `D` nested calls are already open (`Bound_Exceeded`). Depth counts same-group calls since the entry from
  outside the group, so `is_even_u16(16)` (16 calls) is fine and 17 is `Bound_Exceeded` through either entry point. The
  fault is located at the recursive call. A call from outside the group starts at depth 0 and only checks `m >= 0`.
  Recursive state-update procedures work (`Update_Call`); a faulting call leaves the state untouched.
* **Static checks:** a recursive procedure needs a leading `spec.decreases` (`E_RECURSION_NO_MEASURE`, naming the group);
  all members of a group must carry the same `spec.bound` or none (`E_SPEC_INVALID`: the bound limits the nesting depth of
  the whole group, which keeps the emitters' depth chains well defined); `spec.decreases/bound` on a non-recursive
  procedure is `E_SPEC_PLACEMENT`; `spec.invariant` in a procedure header is `E_SPEC_INVALID`. These recursion checks
  only run on a call graph that lowered without other errors (otherwise a half-built graph would produce false reports).
* **Branches:** `break`/`continue` target the innermost loop. Labeled `break`/`continue` is `E_BRANCH_LABEL` (a label on the
  loop itself is harmless). `break` directly inside a `switch` case leaves the switch in Odin, so it is `E_BRANCH`
  (fail closed); `continue` inside a switch is fine. `fallthrough` and `break`/`continue` outside a loop are `E_BRANCH`.
* **Range loops:** the index is immutable (`E_LOOP` when the body assigns it; Odin rejects it too), which the static trip
  count relies on. `for i in 0..<4` stays `E_PLATFORM_INT`; `..=` and C-style loops stay `E_LOOP`.
* `spec.bound(n)` with a non-constant `n` is now `E_NOT_CONST` (it was `E_UNKNOWN_IDENT` in stage 10); a failed header no
  longer adds a second `E_LOOP_NO_TERMINATION`.

## Tests

* `ir/adv_tests/stage11_test.odin` (run with `-define:RAVEN_RUNTIME_CHECKS=true` so the native packages enforce their own
  invariants): lowering structure of 03-06; 3000-vector differentials against the compiled packages for 03, 04 and 06 with
  `check_invariants` on; documented vectors; 05 `gcd_u32` against an independent call-count model (Bound_Exceeded exactly
  when the model needs more than 32 calls), Fibonacci chains, `is_even/odd` up to and beyond the shared bound; loop faults
  (`Bound_Exceeded` at the loop, `Measure_Not_Decreasing`, `Measure_Negative`, `Invariant_Violation`) and the matching
  success cases; `continue` / `break` / nested break / early return semantics; recursion faults (no decrease, negative
  measure, mutual group without a decrease) located at the call; state-update loops and recursion with atomic rollback;
  slice write-back inside a loop; mutants of the corpus sources (`lo = mid`, bounds 2->4 and 2->1, measure `i`, bound 15,
  `gcd(a, b)`, dropped measure, mutated invariant) each changing the outcome; 21 inline rejections with exact
  `CODE line:col` and non-empty messages; loop-state analysis (`state_locals`, `mut_borrows` through a callee, group numbering);
  leak check.
* Positive corpus beyond the native packages: `tests/adv_corpus/stage11/valid/loops` (nested break, continue, a loop in a
  state update, slice fill, recursive state update, recursion over an array), checked by real `odin check` and
  compared with the native build.
* Negative corpus: `tests/adv_corpus/stage11/invalid/{branches,loops,recursion,spec_misuse}.odin` with `// expect: CODE line:col`
  headers; the script also asserts what the real compiler says about each file.
* Snapshots: `tests/adv_corpus/stage11/golden/*.json` (`ADV_UPDATE=1` rewrites them).

## Changes to stage 10 artifacts

* The stage 10 goldens `02_slices.json` and `arrays.json` were regenerated: the range loop's `i += 1` moved from the body to
  `post`, and loops gained `state_locals` / `mut_borrows`. Nothing else in them changed. Core-fragment snapshots are unchanged.
* `tests/adv_corpus/stage10/invalid/loops_spec.odin` lost its `E_BRANCH 49:13` expectation: a `break` in a loop is valid
  in stage 11 (the file now yields 37 diagnostics instead of 38). The stage 10 gate still passes.

## Known limits and notes for the emitters

* Quint: dynamic loops and recursive procedures without an explicit bound must fail with `E_QUINT_REQUIRES_BOUND`
  (`raven-ir bounds` lists them); static range loops need none.
* Native Odin ignores `spec.bound` and loops forever when a measure does not decrease, so those faults are model-only
  (same split as `tests/parity_native/reference.py`).
* A faulting call of a pure procedure that already wrote through a slice parameter does not roll the caller's array back
  (stage 13).
* Invariants are evaluated only on request; they are annotations for the proofs otherwise.
* Files: `ir/types.odin`, `ir/frontend.odin`, `ir/lower.odin`, `ir/advanced.odin`, `ir/advanced_loops.odin` (new), `ir/checks.odin`,
  `ir/eval.odin`, `ir/json.odin`, `ir/cmd/main.odin`, `bin/raven-ir`, `ir/adv_tests/stage11_test.odin`, `tests/adv_stage11.sh`,
  `tests/adv_corpus/stage11/`.
