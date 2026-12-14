# Verifying Raven's IR semantics

Run `mise run test:self` after building the CLI. This checks both the
[production kernel](self-kernel.md) and a second, handwritten Lean model.
The model is independent of the translator. Its relation to the production
kernel is proved against the extracted Lean definitions.

## Claims and boundaries

| File under proofs/self | Scope |
|---|---|
| IrSemantics.lean | The model preserves short-circuiting and propagates nested faults. A failed call exposes the caller's original state. Guard elision and removal of code after returns preserve results. Static fault analysis is conservative. |
| KernelLink.lean | For operands in range, the model agrees with extracted arithmetic and guard decisions. Commit and rollback agree for every observation of the modeled state as a UInt64 handle, including return, fallthrough and fault. |
| NameFreshness.lean | Allocation avoids reserved names in the initial set and produces one distinct name per request. Decimal decoding proves injectivity for local and state suffixes. |
| semantics.lock.json | SHA-256 digests of the reviewed production and proof sources. A changed digest requires review. |

The model covers the core operations represented by its syntax. The proofs
do not establish correctness of parsing, lowering, rendering source text,
the compiler, the native runtime or the complete advanced fragment. Calls
in the model represent their callee bodies. The arithmetic linkage assumes
representable operands. Cloning native state and narrowing intermediate
values in the bridge are checked by tests. Name allocation starts with the
Lean spelling of each name and assumes non-overflowing suffix counters.
The mapping of Odin tokens to Lean spellings remains trusted.

## Repeatable checks

The runner builds the independent files with warnings as errors, audits the
axioms of every explicit theorem and checks the presence of required
statements against the reviewed signatures in `statements.pins.json`.
`tests/self/Contracts.lean` applies selected theorems at their required types
and checks arithmetic boundary cases. The runner compares generated results against the independent model on
24 input grids and checks that a deliberately wrong model fails. The naming
fixture reserves `x_3`, `x_4`, `Mode` and `Mode_state`. It checks the exact
binders, compiles the generated module and executes the generated vectors.

To review a change, compare the changed Odin code with the relevant
definitions and theorem hypotheses. Run the full suite with
`mise exec -- python tests/self/run.py --update-lock` only after that review.
An abbreviated run cannot update the lock. Inspect the digest changes and
run `mise run test:self` without update mode. A digest records which sources
were reviewed. It cannot establish a semantic correspondence by itself.
