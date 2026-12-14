# Fixes for the Odin to Quint extraction review (fable-quint.md)

Files changed: `ir/emit_quint.odin`, `ir/vectors_quint.odin`, `ir/cmd/main.odin`
(Quint sections only). No Lean file, test, fixture, mise.toml or shared doc touched.

## Result

- `mise exec -- bash tests/adversarial/quint/run.sh` (whole suite, final code before the
  single-member-bar tweak below): `70 pass, 0 defect, 0 broken, 0 skip`, exit 0, 416 s.
  Log: `.raven/fable-quint.nfUBuy/run.log`. Fable's fixtures are unchanged.
- After the last tweak (leading bar only for a one-member enum) `odin test ir`: 28 tests pass.
  The suite was not re-run in full after that tweak (a full run is running elsewhere); the
  tweak only changes the text of multi-member enums back to the previous form, and q01 is
  covered by the earlier targeted run (`PASS F5`, generated module typechecks) and by the
  probe below (`type Only = | Only_A` typechecks).

## Per finding

| ID | Fix | Evidence |
|---|---|---|
| F1, F3 | A renamed parameter gets `p_` prepended until the name is in none of: module identifiers (`q.taken`), earlier parameters, `state_in`, reserved words, builtin operators | q26, q05 PASS on both evaluators |
| F2 | `st: if (last.fault) state_in else last.st` | q19 PASS (5 documented faults agree), c03 state vectors still agree |
| F4 | `BUILTIN_OPS` (the 28 names, each confirmed by `quint typecheck`). A **procedure or constant** with such a name is rejected with `E_UNSUPPORTED_SYNTAX`; a **parameter** is renamed `p_<name>` | q03 PASS by loud rejection; probe `pb` (params `igt allLists fieldNames expect`, fields `eq field`) typechecks |
| F5 | `type X = \| X_A` for a one-member enum | probe and q01 typecheck |
| F6 | type names are now claimed in the same namespace as constructors, constants, procedures | q10 rejected with `E_DUPLICATE_DECL` |
| F7 | non-ASCII enum/member/struct/field/constant/procedure/parameter/local names are rejected (`E_UNSUPPORTED_SYNTAX`) | q09 rejected, 4 diagnostics |
| F8, F9 | `quint_module_name_problem`: ASCII identifier grammar, not `_`, not one of the keywords below; applied to package name, `--module`, and to `quint-vectors` (which also runs the extractor first, so a module the extractor refuses gets no vectors) | q02, q25 rejected |
| F10 | `check-quint` ignores the `// source:` header line (outside the body hash; the source content is covered by the `source-file ... sha256` lines) | F10 PASS, T3/T4 still exit 1 |

## Format semantics checked against real Quint 0.35.0

- Module names rejected by `quint typecheck`: `module const var assume type val def pure
  action run temporal nondet import export if else all any and or iff implies match true
  false int str bool`, `_`, and names starting with a digit. Accepted: `from as Nat Bool
  Set List Map Rec Tup always eventually next enabled assert not size q map to in then
  with Int ite repeated generate`. `from` and `as` are rejected anyway (conservative; they
  are contextual in `import ... from`). Using `RESERVED` for module names would have
  rejected valid names such as `size` or `q`, hence the separate `MODULE_KEYWORDS`.
- `type Only = | Only_A` typechecks (QNT404 without the bar, per the report).
- Record fields named `eq`/`field` and parameters renamed from builtins typecheck.

## Conflicts and decisions

- **q03 vs a rename.** The fixture's native program prints the Quint expression
  `eq(%d, 2)` and expects the Odin procedure `eq` to answer. Quint cannot define `eq`, and
  the existing convention (q17) is to rename reserved names to `u_<name>`, which would make
  `eq(..)` silently resolve to the builtin (the earlier run showed Quint printing a bare
  `false` instead of `{ fault, ret }`). So procedures and constants are rejected loudly
  instead of renamed; the fixture accepts that outcome. Parameters stay renamed because
  nothing refers to them by name. This is stricter than the report's suggested "add to
  RESERVED".
- Single-member enums get the bar only when needed, so the pinned text
  `type Mode = Mode_A | Mode_B` in `ir/emit_quint_test.odin` is unchanged.
- The module-name diagnostic has no source position (`:0:0`) because the name comes from
  the package clause or the command line.

## Remaining gaps

- No new unit tests were added: `ir/emit_quint_test.odin` is outside the files this task
  may edit; the adversarial fixtures are the regression coverage for F1-F10.
- Existing extractions with another `// source:` label now count as fresh; only the label
  is ignored.
- TLC/Apalache, other platforms, `-o:speed` and deep else-if chains remain unmeasured, as
  in the report.
- Probe files are under `.raven/fix-quint-probe/` (not checked in).
