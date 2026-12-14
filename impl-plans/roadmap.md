# Raven Implementation Roadmap (Stages 2–9)

## Current execution

This is the original implementation plan. For the current commands and
verification boundaries see [README](../README.md) and the measured
[results](evidence.md). Run `mise run test` for the full suite. The
`verify` command checks the starter counter and Lean integration.
The native Odin CLI is built into ignored `bin/`. Python 3.13 via mise
runs test drivers. Earlier shell script names below record the initial
design. Stage 9 uses Apalache for symbolic checks and real Quint for
exhaustive enumeration of the two-step layout domain.



## 1. Objective & Comparative Positioning

Raven is a proof-driven Odin toolkit built directly on the existing starter (`mise`, Odin `dev-2026-12`, Quint `0.35.0`, Lean `4.36.0`, Node `24.22.1`). It combines two complementary verification loops:

1. **Specification-to-Implementation Testing (Quint Connect-inspired, Stages 2–3 & 5)**: Complete fail-closed ITF decoding in Odin, schema-driven Odin type and action-adapter generation from `quint typecheck`, declarative typed drivers with field-level diagnostics, deterministic replay, prefix shrinking, and a three-way Quint/Lean/Odin transition contract.
2. **Implementation-to-Proof Extraction (Aeneas-inspired, Stages 6–8 & 9)**: Parsing real Odin source via `core:odin/parser` + `core:odin/ast` into a single source-located, typed verification IR (`raven-ir`) with explicit overflow modeling, then extracting both executable Quint models (for model checking and differential native replay) and pure Lean 4 definitions + proof obligations (for universal contract proofs).

### Exact Comparison Boundaries (No General Parity Claimed)

| Dimension | Reference Tool | What Raven Provides | Explicit Boundary / Out of Scope |
| :--- | :--- | :--- | :--- |
| Model-based testing | **Quint Connect** | Full ADR-015 ITF decoding in Odin; schema-driven Odin types & typed action adapters generated from `quint typecheck --out`; declarative typed `Driver`/`Suite`; field diffs; deterministic replay & minimal failing prefix shrinking. | Offline ITF trace replay (not an online RPC/interactive step runner); sequential deterministic transitions (no concurrent interleaving shrinking); no polymorphic Quint type-parameter codegen, higher-order lambdas, or temporal runtime monitors (`eventually`/`always`). |
| Implementation extraction | **Aeneas** | Single canonical source-located typed IR parsed from actual Odin (`core:odin/parser`); shared extraction to executable Quint and pure Lean 4 with explicit fixed-width wrapping/checked overflow; separate independent invariant & theorem files; staleness diff gates. | Odin has no borrow checker. Raven supports a strict, fail-closed pure + single-mutable-state (`^State`) fragment: fixed-width ints (`i8..i64`, `u8..u64`), `bool`, value `struct`, `enum`, pure procs, `if`/`switch`, single-state updates. No general pointer aliasing, heap allocation, slices/maps, unions, global mutable state, IO, recursion, or unbounded `for` loops. |

---

## 2. Preserved Stage 1 Baseline (Invariant Across All Stages)

All existing starter infrastructure and interfaces remain intact and backwards-compatible:

- **Toolchain & Tasks**: `mise.toml` (`odin`, `node`, `java`, `quint`, `lean4`), tasks `build`, `run`, `verify`, `test`, `prove`, `replay`, `model`, `verify:lean`.
- **CLI Entrypoints**: `bin/raven`, `bin/raven-quint`, `bin/raven-lean` (new subcommands are additive; existing positional arguments remain valid).
- **Starter Examples & Runners**: `specs/counter.qnt`, `counter/counter.odin`, `replay/main.odin`, `proofs/Verified.lean`, `src/main.odin`, `quint-odin/replay.odin`, `quint-odin/shrink.mjs`, `lean-odin/{bindings.mjs,lean.odin,runtime.c}`.
- **Tests, CI & Skills**: `tests/negative.sh`, `.github/workflows/verify.yml`, `AGENTS.md`, `README.md`, and byte-identical `.claude/skills/` & `.codex/skills/` (`odin-coding`, `raven-lean`, `raven-quint`).
- **Artifacts Discipline**: Generated traces, `.olean` files, C outputs, and compiled binaries stay under `.raven/`; minimized regression traces live under `tests/`.

---

## 3. System Architecture & Dependency Graph

```mermaid
flowchart TD
    S1["Stage 1: Preserved Starter Baseline"]
    S2["Stage 2: Full ITF Decoder in Odin (quint-odin)"]
    S3["Stage 3: Declarative Typed Driver, Schema Codegen & Shrinking"]
    S4["Stage 4: Hardened Lean ABI, Init & Multi-Function Proofs (lean-odin)"]
    S5["Stage 5: Quint + Lean + Odin Common Transition Contract"]
    S6["Stage 6: Odin -> Source-Located Typed Verification IR (raven-ir)"]
    S7["Stage 7: IR -> Executable Quint Extraction & Differential Replay"]
    S8["Stage 8: IR -> Lean 4 Extraction & Proof Discharge"]
    S9["Stage 9: Realistic Examples, Full Gates, Skills/Docs & Template Check"]

    S1 --> S2
    S1 --> S4
    S1 --> S6
    S2 --> S3
    S3 --> S5
    S4 --> S5
    S6 --> S7
    S3 --> S7
    S6 --> S8
    S4 --> S8
    S5 --> S9
    S7 --> S9
    S8 --> S9
```

### Core Architectural Layers

1. **Trace & Testing Layer (`quint-odin/`)**:
   - Strict JSON/ITF scanner (`json_strict.odin`) + complete ITF value AST & checked native conversions (`itf.odin`).
   - Declarative typed test suite, diff diagnostics, and triple-oracle harness (`driver.odin`, `contract.odin`).
   - Quint typechecked-IR code generator (`codegen.mjs`) and minimal-prefix shrinker (`shrink.mjs`).
2. **Verified Native FFI Layer (`lean-odin/`)**:
   - Dual-source ABI validator (`bindings.mjs` + Lean signature/axiom checker) cross-checking Lean source signatures against generated C `LEAN_EXPORT` prototypes.
   - Idempotent, `pthread_once`-guarded runtime initializer (`runtime.c`) with `raven_is_initialized()` probe.
3. **Verification IR & Extraction Layer (`ir/`, `bin/raven-ir`)**:
   - Pure Odin front-end built directly on `core:odin/parser` and `core:odin/ast` (`ir/{types,frontend,checks,json}.odin`).
   - Dual backends consuming the exact same `ir.Module`:
     - `ir/emit_quint.odin` -> executable Quint (`specs/extracted/*.qnt`) with explicit fixed-width modular/checked arithmetic helpers.
     - `ir/emit_lean.odin` -> pure Lean 4 definitions & proof obligations (`proofs/extracted/*.lean`) using native `UIntN`/`IntN`/`Bool`/`structure`/`inductive`.
   - Separate handwritten verification harnesses (`specs/*_spec.qnt`, `proofs/*Proofs.lean`) with mandatory staleness diff checks (`check-quint`, `check-lean`, `check-codegen`, `lean.odin` diff).

---

## 4. Detailed Stage Plans (Stages 2–9)

### Stage 2: Complete Fail-Closed ITF Decoding in Odin

- **Dependencies**: Stage 1 (`odin`, `quint`).
- **Architecture**:
  - **Strict JSON Pre-Pass / Parser (`quint-odin/json_strict.odin`)**: Odin's `core:encoding/json` silently overwrites duplicate object keys and parses large numbers through floats unless guarded. Stage 2 adds a strict RFC-8259 / ITF parser over raw UTF-8 bytes that:
    - Rejects duplicate keys in any JSON object, trailing garbage, malformed escapes, and non-integer JSON numbers where ITF integers are expected.
    - Preserves raw canonical integer text for both bare JSON integers and `{"#bigint": "..."}` without passing through `f64`.
  - **ITF Value Model (`quint-odin/itf.odin`)**:
    - `Big_Int`: normalized arbitrary-precision decimal text (`"0"`, `"-12345..."`, rejecting leading zeros like `"00"`, `"-0"`, `"+5"`, whitespace, or non-digits) with checked conversions (`to_i8`, `to_i16`, `to_i32`, `to_i64`, `to_u8`, `to_u16`, `to_u32`, `to_u64`, `to_int`, `to_uint`) failing closed on overflow/underflow.
    - `Value` union: `Bool`, `String`, `Big_Int`, `List([]Value)`, `Tuple([]Value)` from `{"#tup": [...]}`, `Set([]Value)` from `{"#set": [...]}`, `Map([]Map_Entry)` from `{"#map": [[k, v], ...]}`, `Record([]Record_Field)` (plain objects).
    - **Tagged Variant Combinator**: Decodes Quint sum-type ITF records `{"tag": "<Name>", "value": <Value>}` (including unit variants with `{"#tup": []}` payloads) via typed helper `decode_variant`, validating exact key set (`tag`, `value`) and rejecting extra/missing keys.
    - **Structural Fail-Closed Checks**:
      - Deep structural equality `value_equal(a, b)` used to reject duplicate elements in `#set` and duplicate keys in `#map`.
      - Rejects malformed sentinel objects (unknown `#*` keys, extra sibling keys alongside `#bigint`/`#set`/`#map`/`#tup`, non-2-tuple entries in `#map`).
      - Strict record field lookup (`require_field`, `require_exact_fields`) rejecting missing or unexpected fields.
    - **Allocator & Lifetime Model**:
      - `Trace` owns all decoded values inside a caller-supplied allocator (or arena backed by caller allocator) with `destroy_trace` / `destroy_value`.
      - Verified under `mem.Tracking_Allocator` across valid traces and every error return path (0 leaks, 0 bad frees).
    - **Backwards Compatibility**: Preserves `Row`, `Model`, `integer`, and `replay` in `quint-odin/replay.odin` so Stage 1 `replay/main.odin` stays unbroken.
- **File Ownership**:
  - Create: `quint-odin/json_strict.odin`, `quint-odin/itf.odin`, `quint-odin/itf_test.odin`, `specs/itf_showcase.qnt`, `tests/itf/*.json`, `tests/stage2_itf.sh`.
  - Preserve/Optionally delegate: `quint-odin/replay.odin`.
- **Examples**:
  - `specs/itf_showcase.qnt`: Real Quint spec exercising nested `Set[Tuple[int, str]]`, `Map[str, List[Record]]`, sum types (unit + payload variants), negative ints, empty collections, and >64-bit `#bigint` values (e.g., `10^30`).
- **Independently Testable Acceptance**:
  1. `mise exec -- odin test quint-odin` passes all unit, boundary, overflow, duplicate-object-key, duplicate-set-element, duplicate-map-key, malformed-sentinel, and missing-field tests.
  2. `mem.Tracking_Allocator` asserts `0` leaked bytes and `0` bad frees on both valid and rejected inputs.
  3. `bash tests/stage2_itf.sh` runs real `quint run specs/itf_showcase.qnt` to `.raven/`, decodes every generated trace in Odin, validates exact nested values & >64-bit `Big_Int` text, and confirms overflow rejection when converting >64-bit `Big_Int` to `i64`/`u64`.

---

### Stage 3: Quint Connect-Style Typed Drivers, Schema Codegen, Replay & Shrinking

- **Dependencies**: Stage 2 (`quint-odin` ITF decoder).
- **Architecture**:
  - **Schema-Driven Codegen (`quint-odin/codegen.mjs` + `bin/raven-quint codegen|check-codegen`)**:
    - Runs `quint typecheck <spec.qnt> --out .raven/<module>.typechecked.json` and parses Quint's real typechecked IR JSON (modules, `vars`, `typedefs`, records, sum types, sets, maps, tuples, lists).
    - Emits deterministic Odin files (`<pkg>/<name>_types.gen.odin` and `<pkg>/<name>_adapter.gen.odin`) containing:
      - Typed Odin structs and discriminated unions for state, records, and sum/action variants.
      - Generated fail-closed decoders built on Stage 2's `quint-odin` combinators.
      - Fingerprint header comment so `raven-quint check-codegen` diffs freshly generated output against checked-in files and fails on drift.
    - Fails closed with clear error messages if the Quint spec contains unsupported schema constructs (e.g., polymorphic type variables, operator/function types in state vars).
  - **Declarative Typed Driver (`quint-odin/driver.odin`)**:
    - Parameterized `Driver($State, $Expected, $Action)` separating:
      - `decode_action: proc(row: Value, alloc: mem.Allocator) -> (Action, Decode_Error)` (generated),
      - `decode_expected: proc(row: Value, alloc: mem.Allocator) -> (Expected, Decode_Error)` (generated),
      - `apply_init: proc(state: ^State, action: Action) -> bool` (user-bound),
      - `apply_step: proc(state: ^State, action: Action) -> bool` (user-bound),
      - `compare: proc(state: ^State, expected: Expected, diffs: ^[dynamic]Field_Diff) -> bool` (typed field comparison; never populates actual state from expected fields).
    - Structured diagnostics: reports trace path, `#meta` seed/source, step index, failure kind (`DECODE`, `ACTION_REJECTED`, `STATE_MISMATCH`), decoded typed action, and per-field expected vs. actual diffs, plus reproducible single-trace replay command.
  - **Deterministic Replay & Shrinking (`quint-odin/shrink.mjs`)**:
    - Extended backwards-compatibly to accept `--runner <bin>` (defaulting to `.raven/replay` or `RAVEN_RUNNER`), parse both legacy and Stage 3 step failure diagnostics, verify failure determinism across two probes before binary-searching, preserve `#meta`, and fail closed if the trace passes or crashes without a step diagnostic.
- **File Ownership**:
  - Create: `quint-odin/driver.odin`, `quint-odin/codegen.mjs`, `specs/kv_lease.qnt`, `examples/kv_lease/{kv_lease.odin,kv_lease_types.gen.odin,kv_lease_adapter.gen.odin,main.odin}`, `examples/counter_declarative/{counter_types.gen.odin,counter_adapter.gen.odin,main.odin}`, `tests/stage3_quint_connect.sh`.
  - Extend backwards-compatibly: `quint-odin/shrink.mjs`, `bin/raven-quint`.
- **Examples (Two Independent Models + Mutation Tests)**:
  1. **Bounded Counter (Declarative)**: Reuses `specs/counter.qnt` and `counter/counter.odin` via schema-generated types/adapter in `examples/counter_declarative/` (leaving Stage 1 `replay/main.odin` untouched). Mutant: off-by-one cap (`11` instead of `10`).
  2. **Bounded Key-Value Lease Store (`specs/kv_lease.qnt`, `examples/kv_lease/`)**: Independent stateful model with `Map[str, {value: int, expires_at: int}]`, `Set[str]` active keys, logical `clock: int`, capacity bound, and sum-type `Action` (`Init`, `Put(k, v, ttl)`, `Delete(k)`, `Tick(dt)`). Mutant: forgetting to evict keys where `expires_at == clock` on `Tick`.
- **Independently Testable Acceptance**:
  1. `raven-quint codegen` generates clean, compiling Odin types/adapters for both models; `raven-quint check-codegen` passes on fresh output and fails if a generated file is edited.
  2. TLC verifies both `specs/counter.qnt` and `specs/kv_lease.qnt`; real Quint traces pass both declarative drivers with 0 memory leaks.
  3. Both mutants fail replay with exact step/action/field-diff diagnostics, shrink via `raven-quint shrink` to minimal failing prefixes, fail identically on shrunk traces, and pass on the clean implementations.

---

### Stage 4: Hardened Lean 4 ABI Generation, Initialization & Multi-Function Proofs

- **Dependencies**: Stage 1 (`lean 4.36.0`, `odin`, `cc`, `node`). Independent of Stages 2–3.
- **Architecture**:
  - **Expanded Discrete Scalar ABI**:
    - Supported Lean 4.36 exported parameter & return types:
      - Unsigned: `UInt8`, `UInt16`, `UInt32`, `UInt64` -> Odin `u8`, `u16`, `u32`, `u64`
      - Signed: `Int8`, `Int16`, `Int32`, `Int64` -> Odin `i8`, `i16`, `i32`, `i64` (verified against Lean 4.36's actual C prototype types — bridging two's-complement `uintN_t`/`intN_t` representation explicitly via typed Odin wrappers so signed values are never silently misread)
      - Boolean: `Bool` -> Odin `bool` (marshaled explicitly as canonical `u8` `0`/`1` in generated Odin wrapper so invalid non-0/1 bytes can never cross the FFI boundary)
      - Pointer-sized unsigned: `USize` -> Odin `uint` (`size_t`)
    - Explicitly rejected (fail-closed): `Nat`, `Int`, `String`, `Array`, `Option`, structures/inductives, `IO`, closures/higher-order functions, polymorphic/typeclass arguments, `Float`/`Float32`, `lean_object*`, void/unit mismatch, duplicate export names, zero-export modules.
  - **Dual-Source ABI Validation (`lean-odin/bindings.mjs` + `lean-odin/inspect_exports.mjs` / Lean reflection)**:
    - Because Lean 4 erases `Bool`, `UInt8`, and `Int8` identically to `uint8_t` in `.raven/module.c`, `bindings.mjs` cross-checks BOTH the Lean elaborated/exported signatures AND the generated C `LEAN_EXPORT` prototypes in `.raven/module.c`. Any mismatch in symbol name, arity, or C representation fails closed.
    - Generates `foreign` declarations plus clean, type-safe Odin wrapper procedures that assert `raven_is_initialized() == 1` (fail-closed if called before initialization!).
  - **Axiom & Soundness Audit (`bin/raven-lean prove`)**:
    - Keeps `lean -DwarningAsError=true` AND runs a lightweight Lean check verifying that theorems in the verified module depend ONLY on standard kernel axioms (`propext`, `Classical.choice`, `Quot.sound`) — rejecting `sorryAx`, custom `axiom`, `Lean.ofReduceBool`, and `Lean.trustCompiler`.
  - **Hardened Runtime Initialization (`lean-odin/runtime.c`)**:
    - Uses `pthread_once` + atomic status flag to guarantee idempotent single initialization: repeated `raven_initialize()` calls return the cached result cleanly without re-running `lean_initialize()` / `lean_io_mark_end_initialization()`.
    - Exposes `int raven_is_initialized(void)` so Odin wrappers can guard every call.
    - Supports configurable library output names and multi-module targets (`raven-lean bindings/build/run [file] [pkg]`) while preserving Stage 1 defaults.
- **File Ownership**:
  - Update: `lean-odin/runtime.c`, `lean-odin/bindings.mjs`, `lean-odin/lean.odin`, `bin/raven-lean`, `proofs/Verified.lean`, `src/main.odin`.
  - Create: `lean-odin/audit_axioms.mjs` (or Lean helper script), `tests/stage4_lean_abi.sh`, `tests/lean_negative/*.lean`.
- **Examples**:
  - `proofs/Verified.lean`: Preserves `raven_clamp` + `clamp_spec` and adds multi-function verified exports across all supported types:
    - `raven_clamp (pos limit : UInt32) : UInt32` (preserved)
    - `raven_saturating_add_i32 (a b : Int32) : Int32` (signed overflow/underflow saturation)
    - `raven_checked_sub_u64 (a b : UInt64) : UInt64` (saturating sub at 0)
    - `raven_in_closed_range_i16 (x lo hi : Int16) : Bool` (signed comparison -> `Bool`)
    - `raven_abs_diff_u8 (a b : UInt8) : UInt8` (symmetry & upper bound)
    - `raven_align_up_usize (n align : USize) : USize` (bounded alignment / power-of-two guard)
- **Independently Testable Acceptance**:
  1. `raven-lean prove proofs/Verified.lean` passes with `-DwarningAsError=true` and axiom audit passes (only standard kernel axioms).
  2. `raven-lean build` & `raven-lean run` pass exhaustive edge-value checks (`0`, `1`, `-1`, `MIN`, `MAX`, `MIN+1`, `MAX-1`) and idempotent repeated `raven_initialize()` calls.
  3. Negative tests in `tests/stage4_lean_abi.sh` confirm fail-closed rejection for: `Nat`, `Int`, `String`, `Array`, `IO`, struct return, polymorphic export, `sorry`, custom `axiom`, stale `lean-odin/lean.odin`, calling export before `raven_initialize()`, and invalid module paths.

---

### Stage 5: Quint + Lean + Odin Common Transition Contract Integration

- **Dependencies**: Stages 2, 3, and 4.
- **Architecture**:
  - **Triple-Oracle Contract Pattern**:
    - One explicit transition contract defines state schema, actions, and invariants across all three artifacts:
      1. **Quint Specification (`specs/rate_limiter.qnt`)**: Finite-domain model checked with TLC and simulated to emit real ITF traces.
      2. **Lean Proven Transition Semantics (`proofs/RateLimiter.lean`)**: Pure Lean functions (`init`, `refill`, `consume`, `reset`) exported via Stage 4 scalar ABI (returning individual/packed state fields via `raven_rl_*` exports) with Lean theorems proving universal invariant preservation over full `UInt32` inputs.
      3. **Independent Odin Implementation (`examples/rate_limiter/rate_limiter.odin`)**: Clean idiomatic Odin package with zero dependency on `lean-odin` (computes transitions independently).
    - **Triple-Oracle Runner (`quint-odin/contract.odin` + `examples/rate_limiter/verify_main.odin`)**:
      - Decodes each real Quint ITF trace step (Stage 2/3).
      - Runs the decoded action independently on BOTH the Odin state and the Lean-compiled FFI state.
      - Compares all three post-states (`Quint`, `Lean`, `Odin`) on every step:
        - `Odin == Quint`
        - `Lean == Quint`
        - `Odin == Lean`
      - Reports exact oracle pair(s) that diverged (`ODIN != LEAN`, `ODIN != QUINT`, `LEAN != QUINT`) with step index, action, inputs, and full state diff.
- **File Ownership**:
  - Create: `quint-odin/contract.odin`, `specs/rate_limiter.qnt`, `proofs/RateLimiter.lean`, `examples/rate_limiter/{rate_limiter.odin,lean_bindings.gen.odin,verify_main.odin}`, `tests/stage5_contract.sh`.
- **Example**:
  - **Token-Bucket Rate Limiter**: State `{ tokens: u32, capacity: u32, consumed: u32, rejected: u32 }`; actions `Init(cap)`, `Refill(amount)`, `Consume(cost)`, `Reset()`. Invariants: `tokens <= capacity`, `consumed` only increases when `cost <= tokens`, `rejected` only increases when `cost > tokens`.
- **Independently Testable Acceptance**:
  1. TLC verifies `specs/rate_limiter.qnt`; `raven-lean prove proofs/RateLimiter.lean` discharges universal invariant preservation with zero `sorry`/custom axioms.
  2. Real Quint traces pass the triple-oracle runner (`Quint == Lean == Odin` on every step).
  3. **Three-way divergence negative tests** (`tests/stage5_contract.sh`):
     - Odin-only mutant -> fails reporting `ODIN != QUINT` and `ODIN != LEAN`.
     - Lean-only mutant (compiled separate mutated `.lean` module) -> fails reporting `LEAN != QUINT` and `LEAN != ODIN`.
     - Quint-only mutant (perturbed ITF trace) -> fails reporting `QUINT != ODIN` and `QUINT != LEAN`.
     - Prefix shrinking minimizes the failing trace cleanly.

---

### Stage 6: Source-Located Typed Verification IR from Real Odin (`raven-ir`)

- **Dependencies**: Stage 1 (`odin` with `core:odin/parser`, `core:odin/ast`, `core:odin/tokenizer`). Independent of Stages 2–5.
- **Architecture**:
  - **Parser & Typechecker (`ir/frontend.odin`)**:
    - Uses Odin's official `core:odin/parser` and `core:odin/ast` to parse real `.odin` source files (no regexes or custom pseudo-Odin syntax).
    - Attaches `Source_Span{file, start_line, start_col, end_line, end_col}` to every IR declaration, statement, expression, and diagnostic.
  - **Verified Odin Fragment (Explicitly Supported)**:
    - **Types**: `bool`, fixed-width integers (`i8`, `i16`, `i32`, `i64`, `u8`, `u16`, `u32`, `u64`), value `struct` (with supported field types), `enum` (explicit or sequential integer tags).
    - **Constants**: compile-time typed `::` scalar constants.
    - **Procedures**:
      - `.Pure`: value parameters -> value return.
      - `.State_Update`: exactly one mutable `^State` parameter (first parameter) + pure value parameters -> optional pure return; lowered explicitly in IR to a pure state transformer `(State, Args...) -> (State, Ret?)`.
    - **Control Flow & Expressions**: local value declarations/assignments, single-state field reads & assignments (`s.field = expr`, compound assignments desugared), `if`/`else if`/`else`, exhaustive `switch` over enums/integers, `return`, acyclic calls to other verified IR procedures in the module, struct/enum/bool/int literals, unary/binary arithmetic/comparison/logical/bitwise ops, whitelisted pure builtins (`min`, `max`, `clamp`).
  - **Explicit Overflow & Partial-Op Modeling**:
    - Every arithmetic node carries an explicit `Overflow_Mode`:
      - `.Wrap` (default, matching Odin runtime two's-complement wrapping mod $2^W$), or
      - `.Checked` (selected via procedure attribute `@(raven_checked)` or module flag): emits explicit `no_overflow` obligation predicates / `fault` tracking into IR.
    - Division (`/`), remainder (`%`), and bit-shifts (`<<`, `>>`) always emit explicit safety guards (`divisor != 0`, signed `!(lhs == MIN && rhs == -1)`, `0 <= shift < width`) in the IR.
  - **Fail-Closed Rejection Checks (`ir/checks.odin`)**:
    - **Aliasing**: rejects `>= 2` pointer parameters, pointer-typed struct fields, `&expr` address-of, aliasing `^State` into locals (`p := s`), returning pointers, or passing `^State` twice.
    - **Effects & Impurity**: rejects imports (IO/OS/FFI), foreign blocks, global mutable variables, `context` access/mutation, `defer`, `using`, heap allocation (`new`/`make`/`delete`/`append`), `for` loops, recursion/mutual recursion, platform-dependent `int`/`uint`, floats, strings, slices, dynamic arrays, maps, raw pointers, unions, `any`, and non-exhaustive enum `switch`.
  - **Canonical JSON Serialization (`ir/json.odin`)**: Deterministic JSON output of `ir.Module` for snapshotting and CLI inspection (`bin/raven-ir check|dump`).
- **File Ownership**:
  - Create: `ir/types.odin`, `ir/frontend.odin`, `ir/checks.odin`, `ir/json.odin`, `ir/ir_test.odin`, `ir/cmd/main.odin`, `bin/raven-ir`, `tests/ir_corpus/{valid,invalid}/*.odin`, `tests/stage6_ir.sh`.
- **Independently Testable Acceptance**:
  1. `mise exec -- odin test ir` passes covering every supported construct (fixed-width ints, `bool`, structs, enums, pure procs, `if`/`switch`, single-state updates, wrapping & checked overflow, div/shift guards) and deterministic JSON output.
  2. Negative corpus in `tests/ir_corpus/invalid/` verifies fail-closed rejection with exact `file:line:col` and error code for every unsupported construct (untyped `int`, multi-pointer aliasing, local pointer alias, `&x`, pointer field, global var, IO import, `for` loop, recursion, slice/map/alloc, non-exhaustive enum `switch`, unknown proc call).

---

### Stage 7: Executable Quint Extraction from `raven-ir`

- **Dependencies**: Stage 6 (`raven-ir`), Stages 2–3 (`quint-odin`), Stage 1 (`quint` + TLC).
- **Architecture**:
  - **Quint Backend (`ir/emit_quint.odin` + `bin/raven-ir extract-quint|check-quint`)**:
    - Translates `ir.Module` directly into executable Quint (`specs/extracted/<name>.qnt`).
    - Embeds source file path + SHA-256 hash header so `raven-ir check-quint` fails on manual edits or stale extractions.
    - Emits explicit fixed-width arithmetic primitives in Quint (since Quint `int` is unbounded $\mathbb{Z}$):
      - `wrap_u8/16/32/64`, `wrap_i8/16/32/64`, `in_uN`/`in_iN` range predicates, checked div/rem/shift helpers returning `{ val, fault }`.
    - Translates IR structs -> Quint record types, IR enums -> Quint sum/tag types, IR pure procs -> `pure def`, IR single-state updates -> pure state transformers `pure def <proc>(s: State, ...) : { state: State, fault: bool, ... }`.
  - **Independent Invariant Harness & Native Differential Replay**:
    - Handwritten `specs/<name>_spec.qnt` imports the extracted Quint module, defines nondeterministic transitions (`init`, `step`), and declares independent safety invariants (including `!fault`).
    - Verified with `quint typecheck` and `quint verify --backend tlc`.
    - Real traces generated via `quint run` are replayed against the **compiled native Odin package** (via Stage 2/3 `quint-odin`) confirming bit-exact agreement between extracted Quint and compiled Odin.
- **File Ownership**:
  - Create: `ir/emit_quint.odin`, `examples/gate_controller/{gate_controller.odin,replay_main.odin}`, `specs/extracted/gate_controller.qnt`, `specs/gate_controller_spec.qnt`, `tests/stage7_extract_quint.sh`.
  - Extend: `ir/cmd/main.odin`, `bin/raven-ir`.
- **Example**:
  - **Access / Pressure Gate Controller (`examples/gate_controller/`)**: Enum modes (`Closed`, `Arming`, `Open`, `Fault`), `u16`/`i32` pressure & threshold fields, pure guard helpers, `switch` state machine, single-state updates. Independent invariants: gate never `Open` above safe threshold, `Fault` is latching until explicit `Reset`, zero overflow faults.
- **Independently Testable Acceptance**:
  1. `raven-ir extract-quint` generates `specs/extracted/gate_controller.qnt`; `raven-ir check-quint` passes and rejects tampered/stale files.
  2. `quint typecheck` and `quint verify --backend tlc` pass on `specs/gate_controller_spec.qnt`.
  3. Real Quint traces replay with 100% agreement against compiled native `gate_controller.odin`.
  4. **Failing Mutant Test**: Mutating `gate_controller.odin` (e.g., opening gate above threshold or omitting fault latch) and re-extracting causes `quint verify --backend tlc` to fail with a counterexample against the unchanged invariant harness.

---

### Stage 8: Lean 4 Extraction & Proof Obligation Discharge from `raven-ir`

- **Dependencies**: Stage 6 (`raven-ir`), Stage 4 (`raven-lean prove` + axiom audit).
- **Architecture**:
  - **Lean Backend (`ir/emit_lean.odin` + `bin/raven-ir extract-lean|check-lean`)**:
    - Consumes the **exact same `ir.Module`** as Stage 7 — no FFI substitution and no handwritten Lean replicas.
    - Emits standalone Lean 4 (`proofs/extracted/<Name>.lean`) with provenance + source SHA-256 fingerprint:
      - Fixed-width types mapped to Lean 4.36's native `UInt8..64`, `Int8..64`, `Bool` (bitvector-backed modular arithmetic matching Odin's wrapping semantics).
      - IR structs -> `structure ... deriving Repr, DecidableEq`; IR enums -> `inductive ... deriving Repr, DecidableEq`.
      - IR pure procs & single-state updates -> pure Lean `def`s; checked/guarded ops emit explicit `no_overflow` / `fault` predicates and named proof obligation propositions.
  - **Separate Proof Files & `.olean` Build Support (`bin/raven-lean`)**:
    - Handwritten proof files (`proofs/<Name>Proofs.lean`) import `proofs.extracted.<Name>` (compiled to `.raven/olean` via `lean -o` with `LEAN_PATH=.raven/olean` — zero Lake/network dependency).
    - Proofs discharge meaningful universal contracts (bounds, invariant preservation, latch/monotonicity, absence of overflow) using pure kernel tactics so the axiom audit verifies ONLY `[propext, Classical.choice, Quot.sound]` (rejecting `sorryAx`, custom `axiom`, `Lean.ofReduceBool`, `Lean.trustCompiler`).
- **File Ownership**:
  - Create: `ir/emit_lean.odin`, `proofs/extracted/GateController.lean`, `proofs/GateControllerProofs.lean`, `tests/stage8_extract_lean.sh`.
  - Extend: `ir/cmd/main.odin`, `bin/raven-ir`, `bin/raven-lean`.
- **Example**:
  - Uses the exact same `examples/gate_controller/gate_controller.odin` as Stage 7, proving universal safety & latch preservation over full `u16`/`i32` ranges (complementing Stage 7's bounded TLC model check).
- **Independently Testable Acceptance**:
  1. `raven-ir extract-lean` emits `proofs/extracted/GateController.lean`; `raven-ir check-lean` rejects manual tampering or stale extraction.
  2. `proofs/GateControllerProofs.lean` compiles cleanly under `lean -DwarningAsError=true` and passes the pure-kernel axiom audit.
  3. **Negative Gates**:
     - Adding `sorry` or a custom `axiom` fails closed.
     - Asserting a false theorem over the extracted definitions fails Lean typechecking.
     - Mutating `gate_controller.odin` and re-extracting breaks the Lean proof.
     - Editing `proofs/extracted/GateController.lean` manually fails `raven-ir check-lean`.

---

### Stage 9: Realistic Stateful Examples, Full Gate Integration, Skills/Docs & Template Verification

- **Dependencies**: Stages 1–8.
- **Realistic Stateful Examples**:
  1. **Tab Focus & Late Async Completion (`examples/tab_focus/`)**:
     - *State*: Fixed-slot tab table (e.g., 3–4 explicit value slots inside `State` struct, each with `status: Tab_Status` (`Closed`/`Loading`/`Ready`), `epoch: u32`, `pending_epoch: u32`, `doc_version: u32`), `active_slot: Active_Tab` (`None`/`Slot0`/`Slot1`/`Slot2`), and global monotonic `next_epoch: u32`.
     - *Transitions*: `open_tab`, `close_tab`, `focus_tab`, `start_load`, `complete_load(slot, req_epoch, doc_version)` (handling late/stale completions arriving after tab switch, reload, or close).
     - *Full Verification*:
       - `raven-ir` -> extracted Quint (`specs/extracted/tab_focus.qnt`) -> TLC checks `focus_valid`, `closed_tab_never_focused`, `stale_completion_ignored`, `no_overflow` (`specs/tab_focus_spec.qnt`).
       - `raven-ir` -> extracted Lean (`proofs/extracted/TabFocus.lean`) -> `proofs/TabFocusProofs.lean` universally proves `stale_completion_is_noop`, `close_updates_focus_safely`, `open_preserves_valid_focus`, `epoch_monotonic`.
       - Native Odin differential ITF replay + mutant (forgetting `req_epoch` check on late completion) caught by TLC, Lean, and replay + prefix shrinking.
  2. **Bounded Layout Engine (`examples/bounded_layout/`)**:
     - *State*: Viewport `{ width: u32, height: u32, gap: u32 }`, 3 panes (`sidebar`, `main`, `inspector`) each with `{ visible: bool, min_w: u32, max_w: u32, width: u32 }`, plus `focused: Pane_Id`.
     - *Transitions*: `init_layout`, `resize_viewport`, `toggle_pane`, `drag_sidebar`, `drag_inspector`, `focus_next`.
     - *Full Verification*:
       - `raven-ir` -> extracted Quint (`specs/extracted/bounded_layout.qnt`) -> TLC checks `fits_viewport` (`sidebar.width + main.width + inspector.width + active_gaps <= viewport.width`), `collapsed_is_zero`, `focused_pane_visible`, `no_underflow`.
       - `raven-ir` -> extracted Lean (`proofs/extracted/BoundedLayout.lean`) -> `proofs/BoundedLayoutProofs.lean` universally proves viewport conservation, collapsed-zero width, and no-underflow across full `u32` widths.
       - Native Odin differential ITF replay + mutant (unsigned underflow when viewport shrinks below gap width) caught by TLC, Lean, and replay + prefix shrinking.
- **Full Gate Integration**:
  - `mise.toml` & `bin/raven`: Wire all Stage 1–9 gates (including staleness checks, `odin test`, TLC, native replay, Lean proof + axiom audits, negative & mutant suites) into `mise run verify` and `mise run test`, plus per-stage tasks (`test:itf`, `test:quint`, `test:lean`, `test:contract`, `test:ir`, `test:extract`, `test:examples`).
  - `.github/workflows/verify.yml`: Runs `mise run test` cleanly on CI.
  - **Skills & Documentation**:
    - Update `AGENTS.md`, `README.md`, and keep `.claude/skills/` and `.codex/skills/` byte-identical (`odin-coding`, `raven-quint`, `raven-lean`, plus `raven-ir` skill for the Odin verification IR & extractors).
    - Document exact Quint Connect / Aeneas boundaries and TCB clearly in `README.md`.
  - **Measured Evidence & Gaps (`impl-plans/evidence.md`)**:
    - Record exact commands, exit statuses, timings, TLC explored state counts, trace counts, Lean theorem/axiom audits, mutant/shrink outcomes, and remaining known gaps.
  - **Fresh `ign-template/odin-v1` Checkout Verification**:
    - External template edits are performed by the coordinator (not directly from this repo). Once synced by the coordinator, verify a fresh `ign checkout` into a clean directory (`mise trust && mise install && mise run test`) and record the measured verification output in `impl-plans/evidence.md`.
- **File Ownership**:
  - Create: `examples/tab_focus/`, `examples/bounded_layout/`, `specs/extracted/{tab_focus,bounded_layout}.qnt`, `specs/{tab_focus,bounded_layout}_spec.qnt`, `proofs/extracted/{TabFocus,BoundedLayout}.lean`, `proofs/{TabFocus,BoundedLayout}Proofs.lean`, `.claude/skills/raven-ir/SKILL.md`, `.codex/skills/raven-ir/SKILL.md`, `tests/stage9_examples.sh`, `impl-plans/evidence.md`.
  - Update: `mise.toml`, `bin/raven`, `.github/workflows/verify.yml`, `README.md`, `AGENTS.md`, `.claude/skills/{odin-coding,raven-lean,raven-quint}/SKILL.md`, `.codex/skills/{odin-coding,raven-lean,raven-quint}/SKILL.md`.
- **Independently Testable Acceptance**:
  1. `bash tests/stage9_examples.sh` passes both `tab_focus` and `bounded_layout` end-to-end (IR -> Quint -> TLC -> native replay -> Lean -> axiom audit -> mutants & shrinking).
  2. `mise run test` runs every Stage 1–9 positive, negative, staleness, and mutation gate and exits `0`.
  3. `diff -rq .claude/skills .codex/skills` reports zero differences.
  4. `impl-plans/evidence.md` contains complete, measured verification results (including fresh `ign-template/odin-v1` checkout post-coordinator sync) and an honest gap list.

---

## 5. File Ownership Summary

| Directory / File | Owning Stage(s) | Responsibility |
| :--- | :--- | :--- |
| `counter/`, `replay/`, `specs/counter.qnt`, `tests/negative.sh` | Stage 1 (Preserved) | Original baseline example & regression suite; never broken. |
| `quint-odin/json_strict.odin`, `quint-odin/itf.odin`, `quint-odin/itf_test.odin` | Stage 2 | Strict JSON/ITF parser, value AST, checked native int conversions, leak-free tests. |
| `quint-odin/driver.odin`, `quint-odin/codegen.mjs`, `quint-odin/shrink.mjs`, `bin/raven-quint` | Stage 3 | Schema-driven Odin codegen, declarative typed driver, diagnostics, prefix shrinking. |
| `lean-odin/runtime.c`, `lean-odin/bindings.mjs`, `lean-odin/lean.odin`, `bin/raven-lean`, `proofs/Verified.lean`, `src/main.odin` | Stage 4 | Expanded scalar ABI (`Bool`, `IntN`, `UIntN`, `USize`), dual-source ABI validation, idempotent init, axiom audit. |
| `quint-odin/contract.odin`, `specs/rate_limiter.qnt`, `proofs/RateLimiter.lean`, `examples/rate_limiter/` | Stage 5 | Common transition contract & triple-oracle (`Quint`/`Lean`/`Odin`) divergence checker. |
| `ir/{types,frontend,checks,json}.odin`, `ir/cmd/main.odin`, `bin/raven-ir` | Stage 6 | `core:odin/parser`-based source-located typed verification IR, overflow & alias/effect checks. |
| `ir/emit_quint.odin`, `examples/gate_controller/`, `specs/extracted/gate_controller.qnt`, `specs/gate_controller_spec.qnt` | Stage 7 | IR-to-Quint extraction, staleness check, TLC verification, native differential replay & mutant. |
| `ir/emit_lean.odin`, `proofs/extracted/GateController.lean`, `proofs/GateControllerProofs.lean` | Stage 8 | IR-to-Lean extraction, obligation generation, `.olean` proof build, pure-kernel axiom audit. |
| `examples/{tab_focus,bounded_layout}/`, `mise.toml`, `bin/raven`, `.github/workflows/verify.yml`, `README.md`, `AGENTS.md`, `.{claude,codex}/skills/`, `impl-plans/evidence.md` | Stage 9 | Realistic end-to-end examples, unified gates, synchronized skills/docs, evidence & template verification. |

---

## 6. Soundness Limits & Trusted Computing Base (TCB)

Every verification claim in Raven is scoped strictly to the boundaries below:

1. **Trusted Computing Base (TCB)**:
   - Host OS, hardware, C compiler/linker (`cc`), Odin compiler (`odin` + LLVM), Lean 4 kernel/compiler/`libleanshared`, Node.js, Quint runtime, Apalache/TLC + JVM.
   - `raven-ir`'s front-end (`ir/frontend.odin`, `ir/checks.odin`) and code generators (`ir/emit_quint.odin`, `ir/emit_lean.odin`, `quint-odin/codegen.mjs`, `lean-odin/bindings.mjs`) are **unverified translators**. Their fidelity is corroborated by bit-exact differential ITF replay against compiled Odin and mutation tests, not a mechanized compiler correctness proof.
2. **Model Checking & Trace Replay Limits (Stages 2, 3, 5, 7)**:
   - `quint run` simulation covers only finite sampled traces; passing replay does not prove absence of bugs outside explored traces.
   - TLC (`quint verify --backend tlc`) exhaustively checks only finite state spaces bounded by harness parameters; unbounded/full-width properties require Stage 8 Lean proofs.
   - `shrink.mjs` minimizes prefixes of deterministic sequential traces only.
3. **Lean FFI & Runtime Limits (Stages 4, 5)**:
   - Lean theorems prove properties of the Lean mathematical definition; C ABI marshaling, `runtime.c`, and Odin `foreign` bindings remain trusted.
   - `raven_initialize()` is idempotent once-per-process, but calling Lean exports from threads not attached via `lean_initialize_thread()` is unsupported.
   - Axiom gate allows only standard kernel axioms (`propext`, `Classical.choice`, `Quot.sound`); `sorryAx`, custom `axiom`, `Lean.ofReduceBool`, and `Lean.trustCompiler` are rejected.
4. **Odin Subset, Aliasing & Arithmetic Limits (Stages 6–8)**:
   - Because Odin has no ownership/borrow checker, Stage 6 enforces a strict syntactic single-`^State` fragment and fails closed on pointer aliasing, heap allocations, global mutable state, IO, loops, recursion, slices, maps, unions, floats, and platform-dependent `int`/`uint`.
   - Default fixed-width arithmetic models two's-complement wrapping (`mod 2^W`); checked mode and partial operations (`/`, `%`, `<<`, `>>`) emit explicit guard/overflow obligations. Overflow absence is only guaranteed where explicitly checked by an invariant or discharged by a Lean theorem.
   - In Quint extraction, unbounded `int` is explicitly wrapped with fixed-width helper functions; any bug in those helpers would affect Quint fidelity (mitigated by differential native replay).
5. **Staleness & Contract Fidelity Limits**:
   - Generated adapters, Lean bindings, and extracted Quint/Lean modules can drift if edited manually or left outdated after source changes. Every generated artifact carries a source/hash check enforced in `mise run test`.
   - Independent invariants and Lean theorems are written by humans; proving a weak or tautological contract passes the tools without guaranteeing real-world safety. Stage 3, 5, 7, 8, and 9 mutation tests exist specifically to falsify vacuous specs and proofs.
