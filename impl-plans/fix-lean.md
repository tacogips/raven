# Fixes for impl-plans/fable-lean.md (F1-F13)

No git, no Bash scripts, no JS/Perl. Probes are Python 3.13 and Odin under `.raven/fixlean/`
(`probe.py`, `mutants.py`, `tooling.py`, `golden.py`, `tokens.lean`, `ns.lean`, `gen.lean`),
run with `mise exec --`. `tests/adversarial/lean` was not modified. The adversarial suite was not run.

## Changes

| ID | Change |
|---|---|
| F1, F2 | `ir/emit_lean.odin`: every call is written `_root_.Ns.proc` (calls and update calls); `_root_` is reserved; the namespace is in `used_names`, so a local or parameter named like it is renamed. |
| F3, F9 | rename loop: a taken name gets `_<id>`, `_<id+1>`, ... until it is in neither `used_names` nor the parameters; `suffixed()` puts the suffix inside `«»` (`«δ_2»`). |
| F4 | `fresh()` skips any name equal to a Lean type name of the module. |
| F5 | `ir/lower.odin` `lower_local_decl`: attributes on a local declaration are refused (`E_ATTRIBUTE`). Protects the Quint backend and the IR evaluator as well. |
| F6 | `cli/lean.odin`: `parse_import` accepts leading blanks and `public` / `meta` / `all`; new `lean_drop_stale` removes the `.olean` (and `.ilean`) of every local module that has a source under `RAVEN_LEAN_SRC` and was not built in this invocation, before `prove`, `audit`, `olean` call Lean. An import form the scanner still misses now fails with `object file ... does not exist` instead of loading an old build. |
| F7 | `proofs/GateControllerProofs.lean`: `step_request_open_closed`, `step_tick_arming`, `no_open_before_three_ticks` (no gate is Open after `Request_Open` and at most two ticks), `arming_opens_on_third_tick` (the third tick opens it iff `safe_to_open`). Header comment updated. |
| F8 | `LEAN_TOKENS`: all 211 identifier-like tokens of Lean 4.36's parser table (`getTokenTable` with `import Lean`, `.raven/fixlean/tokens.lean`), checked by `lean_reserved`. Covers the 13 of the finding and the rest. |
| F10 | `ctorElim`, `ctorElimType`, `ofNat_ctorIdx`, `_sizeOf_1`, `_sizeOf_inst` reserved (member names); a procedure or constant named `instRepr<T>`, `instDecidableEq<T>`, `instInhabited<T>` or `<T>` becomes `u_<name>` (`decl_name`). Names found by listing the constants Lean creates for a derived enum and structure (`gen.lean`). |
| F11 | `LEAN_CORE_NAMESPACES` (349 first components of multi-component constants of Lean core, `ns.lean`): the default namespace gets the `Odin` suffix (`package function` -> `FunctionOdin`); an explicit `--module` of such a name is refused. |
| F12 | New `W_ALWAYS_FAULTS` diagnostic (`ir/types.odin`, printed `warning[...]` by `format_diagnostic`). `extract_lean` returns warnings with `ok = true` for division by the literal 0 and a shift by a literal count outside `[0, bits)`; `extract-lean` prints them to stderr and still extracts. |
| F13 | `ir/cmd/main.odin`: `with_source_label` takes the comment prefix; `check-lean` ignores the `-- source:` label like `check-quint` (the source sha256 lines still bind the content). |

## Exact changes for the coordinator

- `cli/lean.odin`: new `is_blank`, `skip_word`, `lean_drop_stale`; `parse_import` rewritten; `lean_drop_stale(&ctx)`
  called after `lean_build_imports` in the `olean` and `prove`/`audit` branches.
- `cli/cli_test.odin` `test_parse_import`: the case `parse_import("  import Foo")` asserted `!ok`, which encoded F6.
  It now asserts leading space, tab and `public import all` are recognised. No other test was touched.
- Regenerated artifacts: `proofs/extracted/GateController.lean`, `TabFocus.lean`, `BoundedLayout.lean`
  (calls are `_root_.`; sources unchanged, same sha256 lines). `tests/ir_corpus/backend_golden/*.lean` already
  equalled the new output byte for byte (checked, 20 files), nothing rewritten by me.
- Added tests in `ir/emit_lean_test.odin`: `test_lean_name_hygiene`, `test_lean_always_faulting_site_warns`,
  `test_static_local_is_refused`.
- `bin/` was not rebuilt; run `mise run build:cli`. `bin/raven-lean` and `bin/raven-ir` are stale until then.
- The harness expects F12 to be visible in `$base.extract`; the warning is on stderr (check that the run script
  captures stderr there).

## Evidence (all complete, exit status shown)

Binaries built privately: `odin build ir/cmd -out:.raven/fixlean/raven-ir -custom-attribute:raven_checked,raven_wrap`,
`odin build cli -out:.raven/fixlean/raven`.

- Fixtures (`python3.13 -I .raven/fixlean/probe.py NAME...`, same method as the harness: odin check, native build and
  run, `extract-lean`, `lean -DwarningAsError=true`, `q2l.py` checks evaluated by Lean; output in `.raven/fixlean/out/NAME/`):
  - l02 12 calls, l03 9, l04 40, l15 6: 0 differences (were wrong values). l05, l11, l08, l10, l13 extract and compile.
  - l16: extraction exits 1 `E_ATTRIBUTE`. l18: exits 0 with two `warning[W_ALWAYS_FAULTS]` lines.
  - controls c01-c12: 1721, 119, 470, 928, 124, 64, 21, 375, 28, 56, 8, 62 calls, 0 differences.
  - r01-r04 still refused with their codes.
- `ir` package tests: 38 passed (`odin test ir ...`). `cli` package tests: 10 passed.
- Production proofs: `RAVEN_LEAN_OLEAN=.raven/fixlean/olean raven lean prove proofs/GateControllerProofs.lean`:
  `definition audit ok (135 declarations)`, `axiom audit ok (129 declarations, 103 theorems, only propext/Classical.choice/Quot.sound)`, exit 0.
  `check-lean examples/gate_controller proofs/extracted/GateController.lean`: ok.
  `lean-vectors --seed 7 --count 40` for the gate controller compiles against the new extraction (exit 0).
- Mutants (`mutants.py`, Perl substitutions of `proof_mutants.tsv` ported to `re`, re-extracted, proofs compiled against each):
  base passes; `early_open`, `never_open`, `stuck_open`, `no_fault_count`, `strict_compare`, `open_unsafe` are all killed
  (F7: `early_open` now fails at `step_request_open_closed`).
- Tooling (`tooling.py`): `check-lean` accepts `dir/case.odin`, `./dir/case.odin`, the absolute path (exit 0) and still
  rejects a body edit (exit 1). `raven lean prove` against an extraction that now says 64000: usual spelling exit 1,
  leading space exit 1 (was 0), `/- x -/ import ...` exit 1 (unknown module, not stale), tab exit 1 (Lean refuses tabs),
  original with leading space exit 0.

## Remaining gaps

- The adversarial Python suite and `mise run test` were not run (instruction). `bin/` is stale.
- F12 is a warning, not an error: a literal fault in a dead branch is legitimate, and Odin defines the native result.
  Only literal operands are detected (division by 0, shift counts); `MIN / -1` and checked overflow of constants are not.
- F8/F11 lists come from Lean 4.36 with `import Lean`; another Lean version can add tokens or namespaces. A collision is
  a Lean error (fail closed), not a silent wrong value. The `--module` of a core namespace is refused, not renamed.
- `lean_drop_stale` deletes oleans in `RAVEN_LEAN_OLEAN` of sources that this run did not build; two concurrent `prove`
  runs sharing one olean directory and importing different modules can remove each other's files (use a private
  `RAVEN_LEAN_OLEAN`, as the harness does).
- F7 proves the arming period through `step`; `update` composes it but no theorem restates it for `update`.
- `tests/ir_corpus/backend_golden` was not regenerated by me and the `BACKEND_UPDATE` baseline path was not used.
