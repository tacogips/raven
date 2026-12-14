# Raven implementation scope

Build on the uncommitted starter in place. The objective is a reusable proof-driven Odin toolkit. Compare with Quint Connect (typed state/action adapters and declarative model-based tests) and Aeneas (extract implementation semantics for proof). Document exact supported boundaries without claiming general parity.

1. Preserve mise, CLI, agent skills, CI and the original test suite.
2. Decode ITF in Odin including nested collections, Set, Map, Tuple, lists, records, tagged variants, arbitrary integer text with checked native conversions. Fail closed on malformed data, duplicates, overflow and missing fields. Test real Quint output and allocation lifetimes.
3. Provide declarative reusable typed state/action tests, schema-driven Odin types and action adapter generation, diagnostics, deterministic replay and shrinking. Exercise at least two independent models with mutation tests.
4. Harden Lean ABI generation, module initialization and checks with additional types, multi-function proofs, edge values and unsupported signature failures.
5. Integrate Quint, Lean and Odin over a common transition contract. Check real generated traces against executable proven semantics and the independent implementation. Ensure divergence causes verification failure.
6. Parse actual Odin into a source-located typed verification IR. Cover fixed-width integers, bool, structs, enums, pure procedures, if/switch and single-state updates. Explicitly model overflow. Reject unsupported syntax, aliasing and effects with diagnostics.
7. Extract executable Quint from this IR, check independent invariants with real tools, compare native transitions and include a failing mutant.
8. Extract Lean definitions and proof obligations from the same IR, discharge meaningful independent contracts with Lean, reject unfinished/stale/false proofs. State trust boundaries. Do not substitute FFI calls or handwritten replicas for extraction.
9. Exercise realistic stateful examples such as tab focus and late completion plus bounded layout. Integrate all gates into mise run test, CI, skills and documentation. Verify fresh ign-template/odin-v1 checkout after sync by coordinator. Keep measured evidence and gaps in impl-plans.

## User direction after review

Odin is authoritative. Prioritize direct Odin -> Quint (primary) and Odin ->
Lean. No new reverse source generation is required. The existing bridge and
trace tests are supporting evidence only. Use the independent reviewer reports
in impl-plans/fable-*.md and run their regression scripts. Do not weaken them.
Measure coverage against impl-plans/parity.md, identifying missing features.
