# Independent tests of advanced extraction

Run `mise exec -- python -I -u tests/adversarial/backends/run.py`.
The suite also runs under `mise run test:adversarial`. Every invocation
builds a private worker and writes its own log under
`.raven/adversarial_backends/run.*/`.

## Findings from the Fable 5.2 review

Fable reviewed the emitters in an isolated checkout. The initial run
reproduced both issues below. The integrated regression tests require
agreement without a list of accepted failures.

| Finding | Reproduction | Repair |
|---|---|---|
| F1, Lean name collision | In `names_dup`, a shadowing local originally became `x_3` when that name already existed. Lean rejected the source. | The core and advanced emitters share `lean_local_name` and `lean_state_name`. Name allocation searches until the candidate is unused. |
| F2, stale Quint reads | In `slice_reread`, incrementing the first item of `[1,2]` returned 1. A prefix sum on `[1,2,3,4]` yielded `[1,3,5,7]`. Native Odin and Lean returned 2 and `[1,3,6,10]` respectively. | In `ir/emit_quint.odin`, `local_ref` reads mutable parameters from the current frame. The test includes whole slices, subslices, records, pointer parameters and two mutable outputs. |

## How to interpret a result

The test creates native drivers from explicit calls, compiles the original
Odin package and runs each call in its own process. It also evaluates the
extractions using Quint's REPL and Lean's `#eval`. The comparison covers
the return value, final state and mutable arguments. The IR evaluator
provides none of the expected values here. For the separate generated
vector suite use `mise run test:parity`.

* A successful native result requires matching components. A missing
  result, timeout, parse error or missing field fails the run.
* Bounds faults require a native diagnostic. In the signed division,
  remainder and unsigned division cases, an independent Odin program
  first demonstrates both a valid result and the signal for a zero
  divisor. A matching signal is supporting evidence. It cannot determine
  the cause uniquely. The fault-order tests swap the first failing
  operation and require both generated targets to report the new fault.
* Model-only calls pin the exact expected fault. Native arithmetic can
  wrap, and some nondecreasing examples would never terminate natively.
  A separate pair of examples exceeds a Quint-only command-line bound
  while checking Lean against a completed native execution.
* `lean_unbounded` requires Quint to reject the package with
  `E_QUINT_REQUIRES_BOUND`. Its Lean calls exercise well-founded recursion.
  Four other packages require specific rejections on both targets.
* Mutation tests compare modified extractions against the original
  outcomes. A compiler error alone never counts as detecting a mutant.

The inputs are finite. These comparisons complement the independent
proofs in `tests/advanced_lean/proofs` and the
[verification of the production kernel](self-kernel.md).
