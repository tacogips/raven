# Adversarial review: Lean proof gate, Lean ABI, multi-module runtime, Quint/Lean/Odin contract

Reviewer: Fable 5.2 (independent). Scope: `bin/raven-lean`, `lean-odin/{audit_axioms.mjs,bindings.mjs,runtime.c}`,
`quint-odin/contract.odin`, `examples/rate_limiter/`, `proofs/{Verified,RateLimiter}.lean`.
No production file, other test, skill or build file was changed.

## Reproduction

```
mise exec -- bash tests/adversarial/bridge/run.sh
```

Last run: exit status **1**, `pass=18 defect=11 broken=0`.
Result log `.raven/fable_bridge_KFyY6w/run.log`; full output of every command
`.raven/fable_bridge_KFyY6w/commands.log`. Each run creates a new `.raven/fable_bridge_XXXXXX/`
and prints both paths. Runtime about 5 minutes (macOS arm64, Lean 4.36.0, Odin dev-2026-12).

Exit 1 is the intended result while the defects below remain. The suite exits 0 once they are
fixed and 2 if a control fails (`BROKEN`, never counted as a defect).

Files under `tests/adversarial/bridge/`: `run.sh`, `tools.mjs` (checked text/trace edits),
`fixtures/*.lean`, `odin/{stub,ib,mm,rl_diff}/main.odin`.

How false positives are excluded: every attack fixture must first be accepted by plain
`lean -DwarningAsError=true`, so a rejection can only come from Raven's gate. Each attack has a
control twin (same file, one token changed) that the gate must reject for the named cause.

## Findings

### 1. `@[implemented_by]`: the proved definition is not the code that runs (B1, B2) — critical

`raven-lean prove` and `raven-lean build` accept a definition marked `@[implemented_by other]`.
Lean theorems are about the definition; the compiler emits `other`. No axiom is involved, so the
audit has nothing to report.

- B1 `fixtures/ImplBy.lean`: theorem `clampApi_le : clampApi pos limit ≤ limit` is proved and
  audited. Expected `raven_ib_clamp(9, 3) = 3` or a rejection. Observed: prove exit 0, build
  exit 0, native result **9**.
- B2: a copy of `proofs/RateLimiter.lean` with `satAdd` marked `implemented_by` a wrapping add.
  Observed: `axiom audit ok … (52 declarations, 24 theorems)`. The native library differs from the
  proved semantics on 5952 of 131072 grid cases (B3).

Mitigation that exists: the triple-oracle runner catches the B2 mutant on the real traces
(`LEAN != QUINT, ODIN != LEAN`, B4). That only helps where traces reach the difference, and
Stage 4 exports (`proofs/Verified.lean`) have no trace oracle at all.

Affected: `lean-odin/audit_axioms.mjs`, `bin/raven-lean`. Same class, not tested separately:
`@[extern]` on a helper. Trust assumption broken: roadmap §6.3 "Lean theorems prove properties of
the Lean mathematical definition" is stated as the only gap; the gate rejects
`Lean.trustCompiler` but not this.

### 2. The axiom audit can be bypassed four ways (A1–A5) — high

| Id | Fixture | Mechanism | Observed |
| :-- | :-- | :-- | :-- |
| A2 | `InternalNs.lean` | Audit skips names where `Name.isInternal` is true. A user namespace `_trusted` qualifies. Inside: `axiom trustMe : False` and a false theorem about an export. | `axiom audit ok` |
| A3 | `PrivateNative.lean` | `private theorem` gets a `_private.*` name, also skipped. Proof by `native_decide`. | `axiom audit ok` |
| A4 | `ShadowNs.lean` | The meta program is appended to a copy of the file and elaborated in the namespace the file leaves open. A local `collectAxioms` shadows `Lean.collectAxioms`. Hides `native_decide`. | `axiom audit ok` |
| A5 | `SkipKernel.lean` | `set_option debug.skipKernelTC true in run_cmd … addDecl` adds a theorem of type `False` with no kernel check and no axiom. | `axiom audit ok (… 2 theorems)` |
| A1 | `SpoofCount.lean` | Summary is read back from stdout, first match wins. A file with zero theorems prints `RAVEN_AUDIT … theorems=1 …`. | `axiom audit ok (1 declarations, 1 theorems)` |

Expected in every case: non-zero exit. Controls A1a–A5a show the same content is rejected when
the trick is removed (`is a custom axiom`, `depends on …native_decide…`, `declares no theorems`,
kernel error).

A2 and A5 let a false theorem pass. A3 and A4 let compiler-trusting proofs pass. A1 defeats the
"nothing is proved" check only. Severity is high rather than critical because each needs
deliberate text in the proof file; an agent asked to "make the proof pass" can write it.

Affected: `lean-odin/audit_axioms.mjs`. Trust assumption broken: roadmap §6.3 "Axiom gate allows
only standard kernel axioms". Root causes: the audit runs inside the audited file's elaboration
context, filters by name, trusts stdout, and never re-checks declarations with the kernel.

### 3. Two modules in one process: one is never initialized, silently (D1, D2) — high

Every library built by `raven-lean build` exports the same `raven_initialize` and
`raven_is_initialized`. With two libraries linked, both Odin binding packages bind to one of them.

- D1: `a.raven_initialize()` and `b.raven_initialize()` both return 1 (three times each).
  Expected `B tag=000b0001` (theorem `mbTag_spec`). Observed **`B tag=00000001`**: module B's
  initializer never ran and its constant reads 0. No error.
- D2: after initializing only A, B's wrapper guard passes and the export runs uninitialized.
  After "initializing only B" the call lands in A's library; B is still uninitialized and A
  runs without having been asked. Expected: panic `called before a successful raven_initialize()`.

D0 checks the fixtures really depend on initialization (the export reads a global that only the
module initializer stores). `proofs/RateLimiter.lean` and `proofs/Verified.lean` are not affected
today only because Lean folds their scalar constants; a boxed or computed constant would be.

Affected: `lean-odin/runtime.c`, `lean-odin/bindings.mjs`, `bin/raven-lean`. Roadmap Stage 4
claims "multi-module targets"; the Stage 4/5 tests only run one library per process.
If the fix changes the Odin-side names (`raven_initialize`, `raven_is_initialized`),
`odin/mm/main.odin` needs the new names; the suite reports that as `BROKEN D0`, not as a pass.

Not measured (macOS only): on ELF without `-Bsymbolic`, the unprefixed `l_*` symbols (here
`l_helper`, defined differently in both modules) can interpose across libraries. D1 would show it
on Linux once initialization is fixed.

### 4. Forged export table changes the generated signature (C1) — medium

`fixtures/SpoofExports.lean` shadows `getExportNameFor?` (same open-namespace mechanism as A4) and
prints its own `RAVEN_EXPORT` line. Expected `raven_se_neg :: proc(a0: i32) -> i32` or a
rejection. Observed `proc(a0: u32) -> u32`. The "dual-source" check cannot catch it because
Int32 and UInt32 erase to the same C type. Fixing the root cause of A4 fixes this.

## Checked and found sound

- C2: generated signed/Bool bindings agree with an Odin reference on 65628 cases (Int8 division
  exhaustive including `MIN / -1` and `/ 0`, Int16/Int64/Bool edges).
- E1: Lean and Odin rate limiters agree on 131072 boundary cases, including states no trace
  reaches (`tokens > capacity`, saturated counters). E1b: the grid kills the Odin mutant.
- E2: +1 on each compared field at the first and last state of a real trace is always reported
  as `ODIN != QUINT, LEAN != QUINT` (8 of 8).
- E3: a non-record state fails with `kind PARSE`, no crash.
- E0: 40 real Quint traces (seed 7) pass the clean runner.

## Not covered

- Ghost fields (`prev_*`, `last_kind`, `last_arg`, `budget_used`) are decoded and never compared
  with `last` or the state. By design per the spec comment; a trace inconsistent only there passes.
- Nothing ties an export to a theorem about it: `theorem t : True` satisfies the gate for any
  export (the Stage 5 Lean mutant relies on this). Roadmap §6.5 lists weak contracts as a limit.
- Lean exports called from a second thread, and initialization failure (`raven_status = -1`).
