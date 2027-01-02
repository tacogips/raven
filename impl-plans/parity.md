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
| Mutation | Explicit state passing and ordered tuple results. Phase 1 checks writeback, ordered stores for coincident local array elements, state array swaps, and rollback after a checked fault. Validate uniqueness of aliases and isolation of state. |
| Failures | Model overflow, division, remainder, indexing, shifts and failed guards. Test partiality and rejection separately. |
| Quint | Typecheck generated actions and run real traces against native code. Run TLC with independent invariants and kill re-extracted mutants. No Lean dependency on this path. |
| Lean | Check generated definitions against independent specifications, termination and preconditions. Reject sorry, extra axioms, stale files and re-extracted mutants. |
| Advanced data | Fixed arrays and slices, checked indexing and writes, nested records and concrete generic instantiations. Phase 1 adds nominal value types, LP64 words, aggregate constants and static field promotion. |
| Bounded procedure locals | Tagged unions, byte strings, dynamic arrays and maps with explicit capacity, and slice fields backed by frozen array owners. The collections task compares evaluator, Quint, Lean and native results and checks source refusals. Public collection types in procedure signatures and state remain open. [Design and checks](../docs/migration/raven-types-2.md) |
| Control flow | Loop state, invariant and decreasing measure or explicit finite bound, and well-founded recursion. Phase 1 adds static `when`, scoped `if` initializers, lazy selections and read-only array or slice traversal. Demonstrate failure outside the domain. |
| References | Read-only references, disjoint mutable updates and write-back for supported borrowed subobjects. Reject escaping or overlapping aliases. |
| Scoped cleanup | Advanced lowering runs defer in LIFO order on block and procedure exit and on loop break or continue. It saves the return value before cleanup and preserves the first fault and caller state. The focused gate compares native calls, verifies the extracted model and rejects a source order mutant. |
| Owned memory | Advanced lowering checks eight owner declarations per procedure and eight cells per container. The focused gate checks pointer, slice and dynamic-array operations, rollback and leak detection in the evaluator, native differential fixtures, Quint and Lean. Extracted results depend on the explicit allocator-success obligations. General aliasing, escaping owners, custom allocators and concurrency remain open. |
| Usability | Source-oriented CLI, reusable proof support, actionable diagnostics, documented assumptions and independent adversarial regression tests. |
| Model simulation diagnostics | Raven checks terminal and guard-local Quint retry products before random simulations, reports slow runs using processor time, and stops over-limit model process groups. See [measurements and remaining gaps](raven-slow-models.md). |
| Project checks | Shared Odin test programs and read-only formal coverage requirements are available through the native CLI. Compatible Quint simulations and refutations share launches and retain per-part reuse keys. The launch-count tests and the Quint 0.35.1 compatibility work are described in the [Quint migration](../docs/migration/raven-quint-once.md). See the [one-owner migration](../docs/migration/raven-one-owner.md) for configuration, adoption, macOS measurements, and the open Linux runtime checks. |

The prepared collections task ran in 26.93 seconds on macOS with 138 rows
per backend. The native drivers ran 90 successful rows and 36 trap rows each.
The 12 capacity rows used independent native capacity and growth checks.

The focused memory gate checks 33 native successes and 39 checked fault vectors
per backend at seed 17, including two isolated native bounds traps. Veil checked
21 states and 45 transitions from one initial state over two steps. Lean audited
five named theorems. Swapping two deferred calls changed 321 to 312, and omitting
a deferred free left one tracked native allocation live. The corresponding
Veil invariants and Lean theorems rejected both source controls.

The focused task took 61.73 seconds including preparation on the repair run,
down from 143.84 seconds in the earlier gate run. It checks the full fixture
with the evaluator, Rust Quint vectors, Lean and native replay. Veil uses a
separate, freshness-checked extraction of the six canonical fixture
procedures reached by its independent spec. The measurement used the existing
Veil cache after an earlier attempt had completed two of those checks.

Stages 6–9 establish the initial fragment. The advanced cases extend it with
positive and negative corpora after the initial fail-closed checks. Keep the
original invalid cases for constructs still outside the supported domain.
Rust-specific traits have no identical Odin construct. Measure instantiated
polymorphic procedures separately. Report every unsupported case.

## Advanced file selection and package imports

| Capability | Evidence |
|---|---|
| Compiler frontend | The advanced import suite passed 31 refusals on Darwin arm64. Compiler-first checks agreed on the diamond's selected files. Editing an inactive body and relocating the fixture preserved the IR dump, Quint output, and Lean output. Windows was checked with synthetic selection cases. |
| Values and computations | The diamond produced 84 indexed, fault-free rows in both generated vector suites and the native replay. The independent probes returned 8, 10, 0, and 6. |
| Mutation | Changing the shared constant made both old extractions stale and changed the zero-input result from 8 to 9. The unchanged Quint zero assertion and four Lean guards failed. Inverting the build guard exposed the dependency's `core:os` import and produced `E_IMPORT` at that file. |
| Allocation refusal | The public linked-package loader rejected 79 single allocation refusals and 79 persistent refusals, with no tracked arena blocks left after destruction. |

`mise run --jobs 2 test:ir-imports` completed in 9.36 seconds including
preparation. The import driver took 5.65 seconds. The results cover the native
Darwin arm64 fixture and the exercised target-selection rows. Live Linux and
Windows parity, cross-target selection, broader build expressions, imported
generics, and writable dependency interfaces remain open. The vector checks
cover their sampled inputs and the independent probes.

### Curated standard library calls

| Capability | Evidence on the pinned Darwin arm64 toolchain |
|---|---|
| Advanced import and call boundary | Seven exact collection paths support the curated calls. The suite rejected 64 cases during check, both extractions, and both vector commands. It covers core mode, skipped and nested uses in selected files, file-local aliases, and a live array borrow. |
| Concrete behavior | The evaluator, Quint Rust, Lean, and native Odin agreed on 1,008 rows across 84 wrappers. Python independently checked the fixed edge witnesses. The fault-only package checked zero divisors, short-circuit behavior, and rollback. |
| Contracts and controls | Lean proves quotient and remainder at divisor 3 for every `UInt8` input against Nat arithmetic. Veil reached three states in the one-step harness. Each source mutant changed its evaluator and native row, made both saved extractions stale, and violated the named Quint test, Veil invariant, and Lean theorem. |
| Allocation refusal | The targeted Odin tests passed with bad-memory tracking enabled. They exercised import binding, selector tracking, expression and long-affix helper allocation, and preservation of caller state on a remainder fault. |

`mise run --jobs 2 test:ir-stdlib` passed in 26.31 seconds with prepared
tools and Veil cache entries. The driver took 26.03 seconds. Quint executes
the directory's vector assertions in source partitions that preserve the
same vector bodies. The results cover the sampled native cases, the emitted
Lean definitions, and the finite Veil harness. Allocator and location types,
mutable memory and slices, atomics, hashing, and the other helper signatures
listed in the [Phase 8 design](../docs/migration/raven-types-8.md) remain open.
Cross-host parity and post-implementation corpus coverage remain unmeasured.

The Odin Phase 1 evidence and remaining language coverage are recorded in the [value types migration](../docs/migration/raven-types.md).

On the pinned Darwin arm64 target, `mise run --jobs 2 test:ir-types` passed
within 120 seconds. It compared 222 vectors over 37 procedures, including
206 native results, 15 native index traps and one
model-only checked overflow. It checked 21 refusal fixtures and caught two
source mutants. The Rust Quint checks cover six checked-update boundary
combinations and two directed reachable transitions. The audited Lean proofs
cover the extracted word successor and checked update.

## Bounded sequentially consistent schedules

| Capability | Evidence |
|---|---|
| Scheduler and mutexes | Veil exhausted 19 states for the protected counter and 18 for the consistent lock order. Rust ITF replay exercised both first workers and terminal idle. |
| Scalar state and atomics | Native Odin, the IR evaluator, Rust Quint and Lean agreed on 26 clean transitions, including wrapping fetch-add, both CAS outcomes, contention and injected misuse. Nine independent Lean theorems passed the axiom audit. |
| Refusals and compatibility | The focused driver checked 19 malformed sources, the core marker rejection and the Odin compiler gate. The ordinary state-update IR, Quint and Lean snapshots matched. |
| Allocation failure | Native replay swept scratch refusals on successful transitions. The Odin publication test swept single and persistent refusals during schedule dump, obligation collection and both extractions, then checked a refused step, a successful retry, the scheduler flags and the unchanged module dump. |
| Source controls | Removing worker 0's lock exposed a conflicting access and a completed counter of 1. Reversing worker 1's lock order exposed both a deadlock and an inversion. Each mutant made its old extractions stale, diverged on a clean native replay, failed its named Lean theorem, and yielded Veil and Rust witnesses. The minimized lost-update and deadlock traces are replayed from `tests/regression`. |

The normal focused run took 42.71 seconds including preparation on Darwin arm64.
The opt-in controls took 177.54 seconds including preparation. The two
inverted-order Veil queries took 57.42 and 63.09 seconds. The model covers two
straight-line workers with up to eight steps each. Dynamic spawning, weak memory,
arbitrary native threads and general happens-before analysis remain open.

## Formatting observations and JSON contracts

| Capability | Evidence |
|---|---|
| Formatting | The advanced fixture exercises the eight print procedures and a 32-byte temporary. The evaluator preserves state on observations and rolls back state on division and indexing faults in print arguments. |
| JSON | The evaluator checks all eight combinations of old state, failure status and decoded boolean. Native Odin supplies status and target values for true, false and malformed input, including a record with an array that fails after a write. Parse and marshal compare their permitted projections with native results. |
| Extraction | Veil exhausted 33 states and 64 transitions at diameter one. Rust Quint produced success and failure traces at seed 17. Lean audited five theorems over arbitrary typed inputs and choices. Both backends ran the generated model vectors. |
| Refusal and mutation | The focused task checked 41 CLI cases and nine loader allocation refusals. Publishing state on JSON error and moving cleanup below the error return each changed native and evaluator results, violated Veil's `safe` invariant, and failed the unchanged Lean `apply_contract` proof. |

On the prepared Darwin arm64 toolchain, `mise run --jobs 2 test:ir-oracles`
passed in 27.68 seconds including preparation. The driver took 21.88 seconds.
The checks concern the supported observations and caller state under the
[documented library assumptions](../docs/migration/raven-types-9.md).
General formatting, owned decoded strings, serialized content, dynamic tree
access, and multiple codec calls in one translated procedure remain open.
