# Advanced IR for nested packages and value comparisons

## Evidence and journey

At 12fe08884001 the 1,170-package scan reports 88 packages with unsupported or repeated
directives, 53 with escaping `".."`, 10 with struct comparisons, 8 with array or slice
comparisons and 7 with rejected switch forms. These are overlapping diagnostic groups.
The scan does not distinguish supported candidates from genuinely unsafe inputs.

* `ir/frontend.odin:160-164,280-285` sends advanced directories to graph discovery.
  `ir/pkg_imports.odin:138-163` already uses cwd when it contains the entry, otherwise
  the entry itself. This both misses external siblings and can cross nested project boundaries.
  The component checks at 390-437 already reject escapes, links and vendor imports.
* `ir/build_tags.odin:72-93,147-159,194-207` handles comma alternatives, negation and
  `#+feature using-stmt` but refuses a second build line and other headers.
  `ir/frontend.odin:856-862` handles declaration privacy with linked restrictions.
  `ir/pkg_scope.odin:94-99,122-127` checks imported privacy but vectors include every unlinked proc.
* `ir/lower.odin:866-902` rejects aggregate equality after type matching.
  `ir/checks.odin:974` enforces scalar equality. Keep that validator strict.
  `ir/lower.odin:2120-2132,2193-2224` rejects init, missing subject and labels together,
  then checks constant cases, switch control flow and exhaustiveness.

From outside a marked tree run `raven-ir check --fragment=advanced tree/a/b`.
Imports of `".."` and `"../c"` should work just as from inside the tree.
Use the same options for obligations, dump, bounds, extraction, freshness and both vector commands.
A selected helper can compare records and choose a result by priority. Only public entry
procedures appear in native drivers. Diagnostics retain entry-relative source locations.

## Interface and boundaries

Add `--workspace-root DIR` to the shared parser in `ir/args/args.odin` and help and
option transfer in `ir/cmd/main.odin`. Append `workspace_root: string` to both
`args.Options` and `ir.Options` (`ir/frontend.odin:21`). Empty means automatic.
Borrow argv for the call. Resolve relative DIR against invocation cwd. Reject repeated,
empty, missing or option-like values and use with core as usage errors after parsing.
Accept only advanced directory operands with an override, rejecting other loads with E_IMPORT.
Keep `ir.load_path(path, opts, backing)` and all other signatures.
`cli/ir.odin:285-324` shares the parser and checks source operands with Odin first.
Keep DIR out of that operand list. The boundary constrains IR discovery, not compiler IO.

Keep all representation and lowering in package `ir`, helpers private. No new dependencies,
kernel changes, wire variants, generated files or backend-specific semantics.
Core keeps its existing behavior including its separate header policy.
Keep unrelated pointer, collection, concurrency and verification work untouched.

## Invariants and implementation choices

**One boundary per graph.** Explicit DIR wins and must be an existing ancestor or the entry.
Otherwise walk upward from the entry to the first regular raven.json or .git directory
or regular worktree .git file. Never follow the marker. Stop at filesystem root.
Only absent markers allow continuing. Fail closed on ambiguous types or IO errors.
Without markers preserve the current cwd-or-entry rule. Keep graph.root at the entry for
labels, native imports and hashes. Change graph.boundary only. Never rediscover in dependencies.
Walk raw target and override components with lstat before canonicalization can erase links
or a detour through vendor. Check every import segment including those before `..`,
reject case-insensitive vendor, sibling prefix tricks, links even within the tree and
any step above the boundary even if it later returns. Preserve identity and cycle checks.
Use E_IMPORT at the offending import or operand and E_IO for unreadable source files.
Assume a stable checkout during the run. Concurrent filesystem replacement remains open.

**Selection precedes parsing and hashing.** Extend Build_Selection with visibility
(public, package, file). Preserve suffix filtering, BOM, comments, line counts and feature handling.
AND every build line with the suffix, OR its validated comma alternatives.
Parse every header directive even after a false predicate. Exact `#+ignore` excludes the
file before parsing its body, imports or hashing. Maintain existing malformed package checks
for build-filtered files. Accept exact `#+private file` and `#+private package` once.
Recognize the exact `#+vet` token with native lint options, leaving lint validation to Odin.
Reject malformed privacy, ignore arguments, unknown directives and bad build terms at
their own lines with E_UNSUPPORTED_SYNTAX. No selected directory files remains E_IO.
Share metadata across graph and direct inputs (`ir/frontend.odin:299-316,530-544`).
Hash original selected bytes. Preserve offsets if masking accepted directives for the parser.

**Scope follows the declaring file.** Record visibility on the syntax file and Entry
before origin registration. Package-private entries share the package table and fail
external selection. File-private entries go in a separate file table, never pkg.by_name.
After collection give each private file a lookup map overlaying its own names on package
names. Activate that view for signature, constant, type and body resolution and restore
the previous one on every exit. Keep local shadowing. Use deterministic file ordinals
in collision-checked internal names for same-spelled file locals. Check duplicates within
a file. Reuse the scope hooks in `ir/pkg_scope.odin:16-51` even for one package, without
turning on linked generic restrictions. Exclude hidden procedures from both vector paths
via is_vector_proc, including unlinked modules with directives. Keep the existing
explicit attribute refusal in linked packages. Refuse unsupported visibility combinations.

**Compare values once.** In new `ir/realworld_lower.odin` lower advanced Eq/Ne on identical
nominal structs and fixed arrays recursively. Accept bool, fixed integer and enum leaves.
Refuse mismatched types, slices at any depth, synthetic collection layouts, pointers and
aggregate ordering with E_TYPE_MISMATCH. Leave existing byte comparisons alone.
Use Field_Read in declaration order and guarded Index_Read at constants 0 through N-1.
Join scalar Eq by And and Ne by Or in a balanced tree, identities true and false.
Check expansion size before constructing nodes, including nested products. Use a documented
4096-leaf limit per comparison and reject excess with E_UNSUPPORTED_SYNTAX.
For simple local reads project directly. For computed operands use a private pure IR helper
taking both values by copy and returning that tree. Call at the original expression site
so both arguments evaluate once in order, including faults, only on the taken path.
Queue helpers separately until after body lowering and before analysis to protect reserved
procedure pointers (`ir/frontend.odin:563-595`). Mark internal helpers ineligible for vectors,
check generated names against user names and preserve spans. No new arithmetic.

**First match wins.** Dispatch before the old switch rejection only in advanced.
Reject labels. Push a scope and emit a Block for init plus switch. Lower a single local
declaration once, then reuse ordinary subject lowering with init cleared on a local AST copy.
The binding expires at block exit. For a missing subject lower each clause body through
lower_breakable with loop=false, preserving switch break refusal and loop continue rules
(`ir/advanced.odin:474-493`). Require bool conditions. OR comma tests left to right.
Fold clauses from last to first into If_Stmt with the unique default as final fallback
regardless of source position. No default means an empty fallback and normal return checking.
Never evaluate later tests after a hit. Preserve duplicate default, fallthrough, label,
subject type and tagged exhaustiveness refusals. Other initializer forms stay unsupported.

**Ownership.** Syntax arena owns paths, file maps, AST and temporary lookup views.
Module arena owns persistent names, origins, nodes and diagnostics. Intern before publication.
Use the existing allocation gates, check capacities, counts, inserts, handles and closes.
Mark allocation refusal even when diagnostics fail. Publish no partial module as successful.
Name pointer owners in lifetime comments, balance scopes on errors, never free or assign
named results in defer. No threads or external resources beyond existing file access.

## Acceptance and controls

Add `tests/ir_realworld.py` using Python 3.13 standard library, argv arrays, foreground
children and unique Raven output. Follow `tests/ir_imports.py:146-204` for a single combined
fixture, seed 7, count 8. Log commands, exit codes, full outputs and wall time. Fail at 120 s.
Run native check, check and obligations, extract both models, check freshness and typecheck.
Execute Rust Quint runs and Lean guards for every exported wrapper. Compare both evaluator
expected files and native drivers bytewise, compile one checked driver at -o:none and compare
every live row. Assert exact wrapper coverage, nonzero counts and fixed results independently.

* Tree with parent constant 3 and sibling procedure adding package-private 4 gives 7.
  Gate 4 on two matching lines plus vet. Include poison files with first or second false,
  and ignored invalid body. Two file-private helpers of identical name each call a local
  declaration. Verify internal bindings in dump and absence from drivers. Test package
  and file visibility failures with compiler bypass as well as native checks.
* Check automatic roots from inside and outside, both marker forms, nearest nested marker,
  explicit override and unmarked fallback. Refuse nonancestor, links in entry, marker,
  override, source and imports, vendor detours, escape and reentry, cycles and bad CLI forms.
  Check precise code and line without compiler masking. Mutating skipped bytes leaves
  extraction fresh. Changing selected 4 to 5 makes both freshness checks fail.
* Fixed wrappers compare equal copies, first-only and last-only differences in a nested
  record and standalone array. Expect (true,false), (false,true), (false,true) for (==,!=).
  Check a computed operand, enum and bool leaves, mismatched lengths, distinct records,
  slice fields, expansion overflow and ordering. Check core refusals independently.
* For inputs 0, 1, 2 use guards x < 2 then x == 1 with returns 10, 20, default 30.
  Expect 10,10,30. Also exercise a reachable second arm, comma list, no-match continuation,
  skipped faulting guard and init binding a helper result 7 with case 7 returning 40.
  Refuse non-bool guards, duplicate defaults, escaped init names, labels and switch break.
* Independent Quint assertions and named Lean theorems for fixed witnesses must pass cleanly.
  For checked guard division prove zero is skipped on a hit and faults when reached,
  and check the same fault tag in Quint. Keep faulting inputs out of normal native replay.
  Keep Veil available through the existing gates. No new persistent transition system,
  arithmetic kernel or unbounded proof claim. Finite vectors do not prove translation.
* In separate source copies change a last-element inequality witness to compare a value
  to itself, then independently swap overlapping guards. Require the affected native row,
  evaluator result, named Quint assertion and corresponding unchanged Lean theorem to
  disagree with the clean contract for each fresh extraction. Require clean audit first,
  expected semantic diagnostics and successful mutant compilation. Crashes, unrelated
  errors, timeouts and missing runs never count as detection.

## Task and implementation order

Add the following to `mise.toml` and append `"test:ir-realworld"` to `[tasks.test]` depends.

```toml
[tasks."test:ir-realworld"]
depends = ["test:prepare"]
description = "Check advanced workspace imports, file directives, equality and switches across four executions"
run = "python3 -B tests/ir_realworld.py"
```

1. Pin the independent rows and refusal fixtures. In `ir/build_tags_test.odin:45` expect
   inclusion. In `tests/ir_imports.py:335-336` replace the obsolete repeated-line refusal
   with a malformed second line. Give isolated escape fixtures their own marker at cwd
   so the enclosing checkout cannot widen them (`tests/ir_imports.py:298,344-348,382`).
   Keep the exact Stage 10 and 14 negative counts by testing unsupported array operations
   and mismatched shapes. Repair the Stage 14 mutant to valid whole-array equality.
   Resolve only the harness-owned scratch directory before constructing positive source paths.
   Keep refusal paths raw. Name the vendor collection fixture directory vendor-collection.
2. Wire shared options, then implement discovery and component checks in `ir/pkg_imports.odin`.
3. Implement header selection in `ir/build_tags.odin`, propagate scope in frontend and pkg_scope.
4. Add private lowering helpers and minimal dispatch in `ir/lower.odin`. Verify emitted trees.
5. Register the task, run the four executions and controls, then the import and full suites.
   Run prebuild after each edit, safety scan against base and record measured results separately.

## Verification status

| Area | Focused evidence |
| --- | --- |
| Workspace and directives | Markers, explicit boundaries, file privacy, path refusals, selected-byte hashing and both freshness checks passed. |
| Equality and switches | 264 rows across 22 public wrappers matched the evaluator, Rust Quint, Lean and native Odin. Lean audited 23 named theorems, including the reached division fault. |
| Source controls | Self-comparison changed the last-field witness from false to true. Swapping overlapping guards changed the priority witness from 10 to 20. The unchanged Quint and Lean contracts rejected both fresh extractions. |

The focused suite passed in 43.49 seconds after repairing three failures from the first gate.
The advanced suite retained 37 exact Stage 10 diagnostics and all 38 Stage 14 cases, the twin
and eight repairs. The backend suite matched 40 core outputs and compiled the mixed Lean sample
after checking its missing Quint bound. The import suite passed all 31 refusals, including the
vendor collection diagnostic at the import line. Concurrent filesystem replacement and the post-change scan remain open.

## Gekko gaps

None observed. This slice touches no rendering or platform primitives. No duplicated
application code was encountered. Standard library imports and IO remain out of scope.
