# Stage 8: Lean 4 extracted from Odin (`raven-ir extract-lean`) and proved

## What exists

- `ir/emit_lean.odin`: `ir.Module` -> standalone Lean 4, from the same module the Quint backend uses
  (no FFI call, no handwritten replica). `bool` is `Bool`, integers are the native `UInt8..64` /
  `Int8..64` (native wrapping arithmetic = Odin's default), enums are `inductive` types with a
  `T.value : T -> Int` function (the Odin enum value, used by casts and ordering), structs are
  `structure ... deriving Repr, DecidableEq, Inhabited`, constants are `def`s, everything lives in
  `namespace <CamelCasePackage>`.
  - Guarded operations are named helpers, emitted only when used: `raven_{add,sub,mul}_<k>` (checked
    `+ - *` and unary `-`), `raven_{div,rem}_<k>` (zero divisor, signed `MIN / -1`),
    `raven_{shl,shr}_<k>` (shift count in `0 <= n < width`) and the total `raven_ofint_<k>`,
    `raven_{shl,shr}_raw_<k>`, `raven_min/max`. They return `none` exactly where `ir/eval.odin` raises a Fault.
  - A procedure that can fault returns `Option R`, one that cannot returns `R` (a call of a faulting
    procedure, checked arithmetic, a possibly-zero divisor or an unchecked shift count make a procedure
    faulting). A State_Update procedure is `(State, args) -> State` / `-> State × R` (or the `Option` of
    that): a fault is `none`, so a caller's state is untouched by construction.
  - Bodies are Lean `do` blocks (`let mut`, `return`, `match`, `if`) with the control flow of the Odin
    source; faulting subexpressions are bound with `←` in evaluation order, `&&` / `||` keep short-circuit
    evaluation. Statements after an always-returning statement are dead code in Lean and are not emitted;
    an enum `match` omits a default arm when every member is listed.
  - For every faulting procedure: `<proc>_no_fault ... : Prop := (<proc> ...).isSome = true`, the named
    proof obligation, and a `-- fault site file:line:col: kind (type)` comment per site (from `raven-ir obligations`).
  - Header: source SHA-256 per file and a hash of the body; `check_lean_text` classifies a file as `Ok`,
    `Malformed`, `Edited` (body no longer matches its hash) or `Stale` (intact but not the current
    extraction). `check_extraction_text` is shared with the Quint backend (the Quint behaviour is unchanged).
- `ir/vectors_lean.odin`: differential vectors. Same inputs as the Quint vectors; every expected value
  comes from the IR evaluator and is written as a Lean `#guard decide (call = expected)` (or
  `#guard call.isNone` for a fault) over the extracted definitions.
- CLI: `raven-ir extract-lean [-o FILE]`, `check-lean PATH FILE`, `lean-vectors PATH -o FILE [--import MOD]`
  (`--module` sets the Lean namespace). The wrapper scripts were extended and the other party's port to
  `cli/` carries the same commands.
- `raven-lean`: `olean FILE` compiles a module (and the local modules it imports) to `$RAVEN_LEAN_OLEAN`
  (default `.raven/olean`, no Lake, no network); `prove` and `audit` first build every local import
  (`import proofs.extracted.X` -> `proofs/extracted/X.lean`, root `$RAVEN_LEAN_SRC`), run the new
  `audit_axioms.mjs defs` audit on it (same checks, no theorem required) and put the oleans on `LEAN_PATH`.
- `lean-odin/audit_axioms.mjs`: new `defs` mode; the one exception to the `implemented_by` ban is the
  `T.ctorIdx` / `T.ctorIdx._impl` pair that Lean 4.36 itself generates for enumeration types
  (checked: the name is `ctorIdx`, its prefix is an inductive type, the target is `<name>._impl`).
- Checked in: `proofs/extracted/GateController.lean` (generated from `examples/gate_controller`, the same
  source as Stage 7) and `proofs/GateControllerProofs.lean` (handwritten, 39 theorems).
- `tests/stage8_extract_lean.sh` (phases `unit,check,build,diff,prove,negative,mutants`, or positional
  phase names), `tests/lean_error_theorems.mjs` (attributes compiler errors to the declaration that
  contains them), `ir/emit_lean_test.odin` (7 tests). `mise run test:extract-lean`, and the last step of `mise run test`.

## The proofs (`proofs/GateControllerProofs.lean`)

The statements describe a pressure gate and are not restated from the code; they range over every u16
pressure, i32 threshold, u8 arming counter and u32 fault counter.

| Contract | Theorem(s) |
|---|---|
| never Open above the threshold; only Open after a full arming period | `reachable_open_safe`, `reachable_open_armed` (induction over `Reachable`: `init`, `sense`, `step`, `update`), via `GateInv` preserved by `init_spec`, `sense_inv`, `step_inv`, `update_inv` |
| Fault latches until Reset | `step_fault_latch`, `sense_latch`, `update_fault_latch`, `step_reset`, `update_reset_leaves_fault` |
| fault counter never decreases, saturates at u32 max | `saturating_incr_spec`, `enter_fault_spec`, `sense_faults_monotone`, `step_faults`, `update_faults_monotone` |
| no overflow on reachable states (the extracted obligations) | `reachable_no_fault`: `enter_fault_no_fault`, `sense_no_fault`, `step_no_fault`, `update_no_fault`; `step_total`, `sense_total`, `update_total` |
| arming counter | `next_arm_ticks_ok` (value `min (t+1) 3`), `next_arm_ticks_fault` (faults exactly at 255) |
| headroom arithmetic | `headroom_wraps` (wrapping `bmod 2^32`), `headroom_checked_ok`, `headroom_checked_fault`, `safe_to_open_iff` |
| the one operation that can overflow | `margin_fault_iff` (faults exactly when `threshold - pressure < -2^31`), `margin_value`, `margin_total` (a threshold at least 65535 above the i32 minimum cannot fault) |

Only `simp`, `omega`, `cases`, `by_cases`, `split`, `rfl` and structural `induction` are used.
`margin` is deliberately outside `reachable_no_fault`: a reachable state can have a threshold so close to
`i32::MIN` that `margin` overflows, and `margin_fault_iff` states exactly when.

## Measured results (every command foreground, exit status 0)

| Check | Result |
|---|---|
| `odin test ir` | 35 tests pass, no leaks (28 before + 7 new Lean tests) |
| `check-lean` on the checked-in extraction | ok; value edited -> "edited by hand"; header edited -> "stale"; foreign file -> "not a raven-ir Lean extraction"; changed Odin source -> "stale" with the first differing line; `for` loop source -> `E_LOOP`, nothing extracted; the extraction is byte-identical when regenerated |
| extraction under `lean -DwarningAsError=true` | compiles; definition audit: 135 declarations, only propext / Classical.choice / Quot.sound |
| Differential, real Lean (`#guard`) vs IR evaluator | gate controller 440, lamp timer 80, the 9 valid corpus packages 1,320 (8 integer widths, bit ops, shifts, div/rem faults, enums, nested structs, state updates, `switch`): 1,840 vectors, 0 disagreements |
| Tampered primitives, same vectors | `raven_add_u8` bound `256 -> 255`, `raven_shr_raw_i64` result `+ 1`, `Int.tdiv -> Int.fdiv` in `raven_div_i32`: each makes `lean` fail |
| `raven-lean prove proofs/GateControllerProofs.lean` | compiles with `-DwarningAsError=true`; axiom audit: 117 declarations, 92 theorems (39 stated + generated), only propext / Classical.choice / Quot.sound |
| Negative gates | `sorry` (rejected, "declaration uses sorry"); custom `axiom` (rejected); false theorem `∀ p t, safe_to_open p t = true` (that declaration alone fails); `native_decide` (rejected as a custom axiom); `@[implemented_by]` (rejected); a file with no theorem (rejected); hand-edited extraction (`check-lean` rejects); an extraction containing `sorry` (refused when built) |
| Re-extracted Odin mutants vs the unchanged proof file | `open_above_threshold` breaks `step_inv` (also `step_total`, `step_faults`: their scripts follow the shape of the arming-tick condition); `no_fault_latch` breaks `step_fault_latch`; `arming_overflow` (`ticks + 255`) breaks `next_arm_ticks_ok`; `strict_compare` (`<` for `<=`) breaks `safe_to_open_iff`; `unsaturated_counter` breaks `saturating_incr_spec`; `wrapping_margin` (checked attribute removed) breaks `headroom_checked_fault`, `headroom_checked_ok`, `margin_fault_iff`, `margin_total`, `margin_value`. The clean extraction passes the same command. |
| Stage 4 (`mise run test:lean`), Stage 5 (`mise run test:contract`), Stage 6 (`mise run test:ir`) | pass (they use the changed `raven-lean` / audit / `ir` package) |
| Quint vectors of the gate controller (`quint test`) after the shared-RNG rename and `check_extraction_text` refactor | 22 groups pass |
| `tests/adversarial/frontend/run.sh` | 45 pass, 0 defect |

`mise run test:extract-lean` takes about six minutes on this machine (differential vectors on 11 packages
and the mutants dominate); a run during the CLI port by the other party took longer than the ten minute
limit of one tool call and is recorded below.

## Deviations, trust boundary and known gaps

- **The translator is not verified.** `ir/emit_lean.odin`, `ir/vectors_lean.odin`, the `raven_*` helpers and
  the IR evaluator are trusted. Their fidelity is corroborated, not proved: by 1,840 differential vectors
  against the IR evaluator (itself checked against native Odin in Stage 6), the tampering tests above, and the
  mutants. A theorem about the extraction is a theorem about the Lean text, i.e. about Odin only as far as
  the translator is right. The Lean kernel, the Lean compiler/interpreter (`#guard` evaluates compiled code)
  and `lean-odin/audit_axioms.mjs` are in the TCB. Lean theorems say nothing about the C ABI or about
  anything outside the verified Odin fragment of Stage 6.
- Proof coverage is the gate controller only: the bit operations, shifts, division and casts of the
  extraction are covered by vectors, not by theorems. Stage 9 adds `tab_focus` and `bounded_layout`.
- The proof scripts follow the shape of the extracted `step` / `sense` (`simp [step, hm]`, cases on the
  arming condition). A harmless refactor of the Odin source can therefore break a proof, and one mutant
  breaks three theorems for that reason. The statements, not the scripts, are the contract.
- Faults are `none`; the evaluator's other fault kinds (which operation) are not distinguished.
  `<proc>_no_fault` is per procedure, the per-site obligations are comments.
- `deriving Repr, DecidableEq, Inhabited` for enums makes Lean generate `T.ctorIdx` with an `implemented_by`;
  the audit allows exactly that pair (see above) and nothing else.
- Quint's `fault` flag leaves other result fields unspecified; Lean's `Option` has no such fields.
- The checked-in Quint extraction `specs/extracted/gate_controller.qnt` is stale at the time of writing: the
  Quint emitter was changed by the other party while this stage ran (a faulting state update now returns the
  incoming state). `raven-ir check-quint` reports it, so the Stage 7 script fails its `check` phase until that
  file is regenerated (`raven-ir extract-quint examples/gate_controller -o specs/extracted/gate_controller.qnt`)
  and its Stage 7 mutant/replay phases are re-run. I did not regenerate it because the change is not mine.
- `tests/adversarial/bridge/run.sh` could not be run: while this stage ran `scripts/` was replaced by the
  `cli/` port and the script itself was being edited (syntax error at line 454, reference to
  `scripts/raven-lean`). The frontend reviewer suite passes. The bridge suite does not touch anything this
  stage changed except `raven-lean`, which Stage 4 and 5 exercise.
- `mise run test` was not run end to end in one call (a single call is limited to ten minutes).
- Skills, README and `AGENTS.md` were not touched (Stage 9).
