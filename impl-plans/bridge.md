# Stages 4 and 5: Lean ABI hardening and the Quint x Lean x Odin contract

Measured on 2026-12-14 (macOS arm64, Odin dev-2026-12, Lean 4.36.0, Quint 0.35.0,
Apalache 0.62.4, TLC 2026.12). `mise run test` exited 0 with all five suites
(Stage 1 verify and negative, Stage 2, Stage 3, Stage 4, Stage 5). Wall time
of the final full run: about 5.5 minutes, dominated by Apalache (36 s in
Stage 5), the TLC runs and the Lean builds.

## Stage 4: hardened Lean ABI (`tests/stage4_lean_abi.sh`, `mise run test:lean`)

Files: `lean-odin/{runtime.c,bindings.mjs,audit_axioms.mjs,lean.odin}`,
`bin/raven-lean`, `proofs/Verified.lean`, `src/main.odin`,
`tests/lean_negative/*.lean`, `tests/lean_negative/uninit/main.odin`.

- **Exports and proofs** (all over the full input range, 10 theorems, audit:
  18 declarations, only `propext`/`Classical.choice`/`Quot.sound`):
  `raven_clamp` (kept, `clamp_spec`), `raven_saturating_add_i32`
  (`satAddI32_toInt`: result is the sum clamped to the Int32 range),
  `raven_checked_sub_u64` (`satSubU64_spec`), `raven_in_closed_range_i16`
  (`inRangeI16_spec`, Bool), `raven_abs_diff_u8` (`absDiffU8_spec`,
  `absDiffU8_symm`, `absDiffU8_le`), `raven_align_up_usize` (`alignUp_spec`:
  0, or n <= r < n + align with align | r; proved for both 32- and 64-bit USize).
- **Dual-source ABI.** `audit_axioms.mjs exports` runs the real Lean elaborator
  and records the elaborated type of every `@[export]`; `bindings.mjs` requires
  it to match the C prototypes in the generated C (name, arity, C type per Lean
  type). Lean erases Bool/UIntN/IntN to unsigned C types, so signedness and
  Bool come from the Lean side and the wrappers bit-cast signed values, send
  Bool as 0/1 and panic on a Bool byte > 1.
- **Wrappers** panic with `called before a successful raven_initialize()` unless
  `raven_is_initialized() == 1`. `runtime.c` uses `pthread_once` plus an
  atomic status; `src/main.odin` calls `raven_initialize()` three times and checks
  the probe before and after.
- **Edge values:** 1234 checks against independent Odin references on 0, 1, -1,
  MIN, MAX, MIN+1, MAX-1 and interior points, all argument pairs/triples.
- **Axiom audit** (`raven-lean prove|audit`): enumerates every declaration the
  file adds to the Lean environment and fails on any axiom outside the three
  standard ones, on custom `axiom` declarations, and on files with no theorem.
- **Negative gates (all pass by failing closed):** Nat, Int, String, Array, IO,
  structure return, polymorphic export, Float, Unit, duplicate export name, no
  exports, `sorry` (via `prove` and via `bindings`), custom axiom,
  `native_decide`, false theorem, no theorem, C prototype tampered
  (`uint64_t` result), exports JSON tampered (`UInt64` parameter), export removed
  from JSON, stale `lean.odin`, three invalid module paths, missing file,
  non-`.lean` file, and an export called before initialization (trap, no
  result printed).
- **Configurability:** `RAVEN_LEAN_{BINDINGS,PACKAGE,LIB,OUT,BIN}`; used by
  Stage 5 for a second module with its own library `libraven_rl`.

## Stage 5: Quint x Lean x Odin contract (`tests/stage5_contract.sh`, `mise run test:contract`)

Files: `specs/rate_limiter.qnt`, `proofs/RateLimiter.lean`,
`examples/rate_limiter/{raven.model.json,rate_limiter.odin,verify_main.odin,*.gen.odin}`,
`quint-odin/contract.odin`, `tests/rl_mutate.mjs`,
`tests/regression/rate_limiter_{odin,lean,quint}_mutant.itf.json`.
`quint-odin/driver.odin` gained the `Contract_Divergence` kind and exposes
`set_failure`/`meta_source` package-wide.

- **Model checking.** TLC cannot represent 2^32-1 ("TLC can't handle a number
  this big"), so TLC runs the same spec with `MAX = 15` (sed-scaled copy, checked
  to differ): 9076 states generated, 1156 distinct, no violation. Apalache checks
  the real u32 width to depth 6 with no violation. A false claim
  (`rejected == 0`) is refuted, so the harness is not vacuous.
- **Lean.** 24 theorems, 51 declarations, standard axioms only: `init_inv`,
  `refill_inv`, `consume_inv`, `reset_inv`, `step_inv` (every op code including
  unknown ones preserves `tokens <= capacity`), `consume_accepts`,
  `consume_rejects`, `consumed_increases_only_when_fits`,
  `rejected_increases_only_when_not_fits`, `satAdd_toNat`, monotonicity and
  capacity lemmas. Exports `raven_rl_{tokens,capacity,consumed,rejected}` run the
  same `step` definition that is proved.
- **Odin** (`rate_limiter.odin`) is written with u64 arithmetic and never
  references Lean.
- **Real traces:** 40 `quint run` traces (seed 7, 25 steps). All pass with
  `QUINT == LEAN == ODIN`, leaks=0, bad_frees=0. Coverage asserted by the
  script: 214 Consume steps that fit, 104 rejected, 2 where the counter
  saturates at 4294967295.
- **Mutants** (each fails with exactly the expected pair set, shrinks by
  prefix, fails the same way on the shrunk trace and the checked-in regression
  trace, and passes on the clean runner):

  | Mutant | Reported pairs | Not reported | Shrink |
  | :--- | :--- | :--- | :--- |
  | Odin `cost < tokens` | `ODIN != QUINT, ODIN != LEAN` | `LEAN != QUINT` | 26 -> 14 states |
  | Lean, separate compiled module | `LEAN != QUINT, ODIN != LEAN` | `ODIN != QUINT` | 26 -> 14 states |
  | Quint trace `consumed + 1` | `ODIN != QUINT, LEAN != QUINT` | `ODIN != LEAN` | 2 states |

  The full mutated Lean file (proofs kept) is rejected by `raven-lean prove`,
  so the proof gate also kills the Lean mutant before any trace is replayed.

## Gaps and trust

- Skills: `.claude/skills` writes were denied in the earlier session and not
  retried. `raven-lean`/`raven-quint` skill text still describes the Stage 1
  scalar ABI and needs the new guidance in both trees together. README is updated.
- TLC checks a scaled instance (MAX = 15); full-width evidence is the Lean
  theorems plus bounded Apalache. The Quint spec is not machine-linked to the
  Lean definitions; agreement is established by trace replay only.
- Lean theorems cover the Lean definitions. `runtime.c`, the C compiler, the
  Odin `foreign` layer and bindings are trusted; the dual-source check catches
  disagreement between two Lean-derived sources but not an ABI mismatch that
  both share.
- Exports of modules that import other compiled user modules are unsupported
  (one standalone module per library).
- Shrinking is prefix-only: the Odin and Lean mutants fail late (step 13) in
  the first failing trace, so the shrunk traces stay at 14 states.
- During this work another process modified `quint-odin/itf.odin` and
  `codegen.mjs`/`shrink.mjs` concurrently (a Stage 2 test failed for a few
  minutes); I did not touch those files and the final full run is green.
