# Odin extraction and Rust comparison

The goal is a practical peer of Rust verification tooling. See the
[Aeneas overview](https://github.com/AeneasVerif/aeneas/blob/main/documentation/aeneas-overview.md)
and [Quint Connect](https://quint.sh/posts/quint_connect).
Quint Connect tests against a separately authored model. Generating Quint from
Odin is an additional Raven requirement. Aeneas extracts a safe Rust subset via
Charon. Odin has no borrow checker. State assumptions and unsupported effects
must be checked explicitly or exposed as proof obligations.

| Capability | Required evidence |
|---|---|
| Compiler frontend | Typecheck genuine Odin packages, resolve names, lower to typed source-located IR. Reject ambiguous or unsupported constructs. |
| Values and computations | Compare real native outputs against both generated targets on arithmetic extrema, records, enums, pure helpers and conditional paths. |
| Mutation | Explicit state passing and returned values. Validate uniqueness of aliases and isolation of state, never silently drop effects. |
| Failures | Model overflow, division, remainder, indexing, shifts and failed guards. Test partiality and rejection separately. |
| Quint | Typecheck generated actions and run real traces against native code. Run TLC with independent invariants and kill re-extracted mutants. No Lean dependency on this path. |
| Lean | Check generated definitions against independent specifications, termination and preconditions. Reject sorry, extra axioms, stale files and re-extracted mutants. |
| Advanced data | Fixed arrays and slices, checked indexing and writes, nested records and concrete generic instantiations. |
| Control flow | Loop state, invariant and decreasing measure or explicit finite bound, and well-founded recursion. Demonstrate failure outside the domain. |
| References | Read-only references, disjoint mutable updates and write-back for supported borrowed subobjects. Reject escaping or overlapping aliases. |
| Usability | Source-oriented CLI, reusable proof support, actionable diagnostics, documented assumptions and independent adversarial regression tests. |
| Model simulation diagnostics | Raven checks terminal and guard-local Quint retry products before random simulations, reports slow runs using processor time, and stops over-limit model process groups. See [measurements and remaining gaps](raven-slow-models.md). |
| Project checks | Shared Odin test programs and read-only formal coverage requirements are available through the native CLI. Compatible Quint simulations and refutations share launches and retain per-part reuse keys. The launch-count tests and the Quint 0.35.1 compatibility work are described in the [Quint migration](../docs/migration/raven-quint-once.md). See the [one-owner migration](../docs/migration/raven-one-owner.md) for configuration, adoption, macOS measurements, and the open Linux runtime checks. |

Stages 6–9 establish the initial fragment. The advanced cases extend it with
positive and negative corpora after the initial fail-closed checks. Keep the
original invalid cases for constructs still outside the supported domain.
Rust-specific traits have no identical Odin construct. Measure instantiated
polymorphic procedures separately. Report every unsupported case.
