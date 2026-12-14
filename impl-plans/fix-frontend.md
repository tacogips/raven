# Fixes for the adversarial frontend review

Source report: `impl-plans/fable-frontend.md`. All nine findings (F1–F9) were
genuine and reproduced. Fable's fixtures and `run.sh` are unchanged.

## Result

```
mise exec -- bash tests/adversarial/frontend/run.sh
summary: 45 pass, 0 defect, 0 broken, 0 skipped   exit 0
log: .raven/fable-frontend.OFwTOE/run.log
```

Before: 36 pass, 9 defect (F1–F9; F1 reproduced as in the report). Also run, with
separate outputs under `.raven/fix-frontend/` (no `mise run test`, no stage6):

- `odin test ir`: 22 tests, all successful.
- A separately built `raven-ir`: the 10 golden IR snapshots are byte-identical
  (`_ret` temporaries still print as `_ret`), all 23 negative-corpus files still
  give their exact `CODE line:col`, and `check` accepts the valid corpus
  (`.raven/fix-frontend/corpus.sh`).

## Changes (`ir/frontend.odin`, `ir/lower.odin` only)

| ID | Fix |
|---|---|
| F1 | `lower_update_call` is split into `lower_update_args` (validate + lower arguments) and `emit_update_call`. `lower_local_decl` lowers the arguments first and then declares the destination, so `x := bump(s, x)` reads the old `x`. Assignment and statement forms use the unchanged wrapper. |
| F2 | `lower_return` lowers the arguments first and adds the `_ret` temporary straight to the locals table with no scope entry, so no identifier can resolve to it. `_ret` is also reserved as a user name (see F3/F4), which avoids a name clash in emitters I may not edit. Golden JSON is unchanged. |
| F3/F4 | New `is_reserved_name` (`i8..u64`, `bool`, `true`, `false`, `nil`, `_ret`). A package declaration, parameter, state parameter or local with one of these names is rejected with `E_DUPLICATE_DECL` (fail closed) instead of modelling shadowing. |
| F5 | `lower_enum` rejects an initialiser that mentions any member name of the same enum (`E_UNSUPPORTED_SYNTAX`), found with `ast.walk`. Odin resolves it to the member, the IR to a package constant. |
| F6 | `lower_update_args` rejects a struct-typed argument that is an addressable path rooted at the state (`s^`, `s.f`) with `E_STATE_ALIAS`. The explicit copy `snapshot := s^` is still accepted. |
| F7 | Constant `clamp` of untyped constants folds as Odin does (`x < lo ? lo : x > hi ? hi : x`). A typed all-constant clamp with `lo > hi` is rejected (`E_CONST_RANGE`); the runtime clamp, which already agrees with native, is untouched. |
| F8 | `check_attributes` rejects `raven_checked` together with `raven_wrap` on one procedure, and any value on them (`raven_checked = false`), as `E_ATTRIBUTE`. |
| F9 | `load_files` rejects a file with a `#+build` line before `package` or an Odin OS/arch file-name suffix (`build_selection_reason`), `E_UNSUPPORTED_SYNTAX`. Applies to `load_source` and `load_path`. |

No new `Diag_Code` was added, so `types.odin` and the JSON/emitter enums are
untouched.

## Checked against real tools

- Every fix is exercised by Fable's fixtures, which compare the evaluator with a
  native `odin build -o:none` run behind the same `odin check` gate as the CLI.
- Build-constraint file suffixes, probed with `odin check` on a package where
  `main.odin` calls `g()` and `m_<suffix>.odin` defines it (darwin arm64 host,
  `.raven/fix-frontend/suffix.sh`): `windows linux amd64 js wasm32 riscv64 i386
  arm32 freestanding orca wasi freebsd openbsd netbsd` exclude the file
  (`Undeclared name: g`). `darwin` and `arm64` are included here but are
  constraints elsewhere. `unix`, `bsd` and `ios` are **not** suffixes in this Odin
  and were left out of the list.

## Conflicts and remaining gaps

- `haiku` and `essence` compiled on this host, so this Odin version does not seem
  to treat them as suffixes; they stay in the reject list conservatively (a file
  named `*_haiku.odin` is a false rejection, never a false acceptance).
- Rejection is deliberately broader than the semantics: a program that legally
  shadows `i32`, `true` etc., names a local `_ret`, uses `@(private)`-free file
  names like `x_linux.odin`, or uses enum initialisers naming earlier members is
  now rejected rather than modelled. The enum rejection also covers valid Odin
  that the frontend already rejected loudly (`E_UNKNOWN_IDENT`); the code differs
  now (`E_UNSUPPORTED_SYNTAX`). Corpus expectations were unaffected.
- `#+build` detection is textual (lines starting `#+build` before `package`); a
  block comment line starting that way is also rejected.
- F6 rejects any struct read rooted at the state; it does not try to model the
  ABI-dependent by-reference threshold.
- No new unit tests were added to `ir/ir_test.odin` (outside the allowed files);
  the adversarial suite is the regression coverage. `mise run test` and the
  stage6 script were not run, as instructed; other workers own those.
- Not covered, as in the report: `ir/json.odin`, Quint/Lean extractors, `-o:speed`
  results, platforms other than darwin arm64.
