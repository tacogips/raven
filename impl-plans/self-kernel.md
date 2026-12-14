# Production kernel verification

On December 14, 2026, `mise run test:self` exited 0 in 553.63 seconds.
The run executed 48 commands. The runner records command arguments, exit
statuses and timings in `.raven/self/evidence.json` and individual logs in
`.raven/self/logs/`.

## Verified scope

The production evaluator uses `ir/kernel/kernel.odin` via
`ir/kernel_bridge.odin` for integer arithmetic and the decision to commit
a call's writes. The emitters consult the kernel's predicates for omitting
division and shift guards. The independent specifications in
`proofs/self/IrKernelProofs.lean` cover the following properties.

* Signed and unsigned bounds, modular wrapping, checked addition,
  subtraction and multiplication for 8, 16, 32 and 64 bits.
* Truncating division and remainder, division by zero and signed overflow.
* Left and right shifts, invalid counts and conditions under which the
  runtime guard can be omitted.
* Atomicity for an abstract sequence of writes, faults and returns.

All 11 generated `*_no_fault` definitions have corresponding audited
theorems. In particular, the signed division theorem requires that the
dividend be representable at the declared width. This is an invariant of
typed operands. A modeled fault such as division by zero is a valid
explicit result of the kernel.

## Measurements

| Test | Observed result |
|---|---|
| Freshness | Current extraction accepted, hand edit and changed Odin source rejected |
| Native Odin | 46 tests passed, including a separate i128 reference and evaluator integration |
| Lean 4.36.0 | 293 extracted declarations and 354 proof-module declarations audited |
| Axioms | 99 explicit theorem statements, 313 theorem declarations including generated ones. Only propext, Classical.choice and Quot.sound allowed |
| Differential evaluation | All 2,304 Lean guards passed for IR vectors with seed 1 and count 64 |
| Negative proofs | Lean rejected sorry and a false theorem. The axiom audit detected a new axiom and native_decide |
| Emitter regressions | Three fixtures passed for local shadowing, a parameter named like a type and a dead switch default |
| Source mutation | All five re-extracted mutants broke the unchanged proof file |

The mutations change the signed addition boundary, omit the minus-one
division check, permit a shift by the bit width, commit after a fault,
and reject a product equal to the limit.

## Trust boundary

Theorems apply to the checked extraction. The translation from Odin,
representation conversions in the bridge, general evaluator traversal,
and the native compiler remain trusted. The evaluator also calls the
kernel when generating Lean vectors. Independent native comparison against
the i128 reference and re-extracted mutants are essential for catching
shared errors. This suite does not prove the entire translator correct.
