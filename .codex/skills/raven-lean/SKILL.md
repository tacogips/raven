---
name: raven-lean
description: Prove Lean 4 functions, maintain scalar Odin bindings and test native calls.
---

Define the full mathematical contract first. Prove it in proofs/Verified.lean
without sorry, admits or new axioms. Run `mise run prove`. Export a raven_ symbol
with unsigned fixed-width parameters and return type. Use
`mise exec -- raven-lean bindings` and inspect the generated ABI diff.
Call raven_initialize once from main before invoking exports. Exercise zero,
boundary and maximum inputs with `mise run run`. Review assumptions at the C
boundary separately from Lean theorems.

For Odin-first proofs build the native CLI with `mise run build:cli`. Inspect
`raven-ir obligations PACKAGE`, then run `raven-ir extract-lean PACKAGE -o proofs/Model.lean`
and `raven-ir check-lean PACKAGE proofs/Model.lean`. Import proofs.Model from
a separate proof file. State the mathematical contract independently, include
failure and state preservation cases, and run `raven-lean prove proofs/Contract.lean`.
Repeat the check after changing the Odin source. Document the extraction and
compiler assumptions separately from the proved Lean statements.
