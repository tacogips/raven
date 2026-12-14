# Repair report: advanced frontend, borrow pass and evaluator (R1, R2, R6, R7, R8)

Scope: only the findings R1, R2, R6, R7 and R8 of `impl-plans/review.md`. R3, R4, R5, R9, template sync, lock and the
full suite are the coordinator's.

## Changes

| Finding | File | Fix |
|---|---|---|
| R1 | `ir/advanced.odin` | `classify_slice_mutation` is now a joint fixed point over all procedures. Per procedure it collects the written locals: assignments, borrowed places and the state place of a `Borrow_Call`, write-backs, and slice arguments passed to a callee that writes through that parameter. A written scoped borrow (`p := &xs[0]; p^ = 1`) writes its source place, transitively. A slice parameter that ends up written is `mutates`, hence `Mut_Slice`. `slice_param_root` also walks `Field_Read` and `Index_Read` (`bump(hs[0].arr[:])`). |
| R1 | `ir/checks.odin` | `validate_module` rejects a `Borrow_Writeback` into a slice parameter still classified `Shared_Slice` (internal error, not silent). |
| R2 | `ir/borrow.odin` | `Return_Stmt` with active written borrows and a value that calls a slice-writing procedure: the value is hoisted into a fresh local `_ret` before the write-backs. The hoist is conditional, so IR and golden snapshots of existing programs are unchanged (the first unconditional version changed the stage 13 golden for `09_borrowed_writeback`; that was removed). |
| R6 | `ir/advanced.odin` | `range_bound_stable` rejects a `Call` with any slice-typed argument (`E_LOOP`, message updated). Pure calls without slice arguments are still accepted. |
| R7 | `ir/advanced_loops.odin` | `analyze_loop` resolves the root of every slice argument given to a writing callee: a slice parameter (also nested) goes to `mut_borrows`, a local goes to the assigned (state) locals, `State_Read` sets `mutates_state`. The loop condition is scanned too. This is the IR info `emit_lean_adv` needs for `let mut s := s`. |
| R8 | `ir/eval.odin` | In exact mode (`ev.exact`, measures) `Div`/`Rem` use unbounded `i128` truncating division with `Div_By_Zero` and signed `MIN / -1` `Div_Overflow`, like `raven_xdiv`/`div_trunc`. |

## Tests

New permanent file `ir/adv_tests/repair_frontend_test.odin`. Each program is also compiled natively in the test package
(`nat_*` twins) and the evaluator result is compared with the native result: scoped slice-element write
(`caller`=42), `Borrow_Call` state on a slice element (2), nested `hs[0].arr[:]` (77), alias of each of the three is
rejected with `E_ALIAS_OVERLAP`, `return bump_ret(p.arr[:])` returns 88 and leaves `s.box.arr[0] == 88`, range bound
with slice-mutating call rejected (`E_LOOP`) and pure bound still accepted, loops writing state / a local array / a slice
parameter part / the condition through slice views (loop info and values), `/` in a measure above 64 bits.

Measured (foreground):

- `mise exec -- odin test ir/adv_tests -collection:raven=tests/parity_native -collection:advc=tests/adv_corpus -custom-attribute:raven_checked,raven_wrap -define:RAVEN_RUNTIME_CHECKS=true -define:ODIN_TEST_NAMES=<the 11 new tests>`: 11 of 11 pass.
- `mise exec -- odin test ir -custom-attribute:raven_checked,raven_wrap`: 46 of 46 pass.
- `mise run test:advanced` (stages 10-14, goldens, native replay, mutants): exit 0 after the conditional hoist; it failed once on the golden diff before.
- `python -I tests/adversarial/advanced/run.py`: 26 pass, 0 defect, 0 broken.

## Not done / remaining

- I did not run the new tests against the unfixed code, so I have not shown that each one fails before the fix. R1 and R7 tests do assert fixed outputs (`Mut_Slice`, loop info) that the review showed wrong.
- `test:advanced` selects tests by its own name filter; the new tests are run directly with the command above, so `tests/adv_stage*.py` does not run them. The coordinator may want to add them to a stage filter (outside my file set).
- The Lean and Quint outputs were not regenerated or compiled. R7 now gives `emit_lean_adv` the loop info (`mutates_state`), but whether `la_emit_loop` emits `let mut s := s` from that was not checked; the review's note about `la_view_root`/`la_scan_args` (`emit_lean_adv.odin`) may still apply, and that file is not mine to change. The same holds for `backend_gate` (`p_s4_s1a`): it should now see `Mut_Slice`, but I did not rerun `raven-ir extract-*` on the probes.
- Frontend `Borrow_Call` places rooted at a still `Shared_Slice` parameter are not covered by the new validator check, only write-backs.
- Not measured: `-o:speed`, other platforms.
