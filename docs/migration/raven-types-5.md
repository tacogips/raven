# Advanced IR for native file selection and local imports

## Contract and evidence

For a stable source tree, accept only if the selected declarations and every resolved
reference agree with native Odin on this target. Every reachable package must pass,
including unused declarations. A missing input, ambiguous selection or unverified edge
rejects the module. A diamond contributes one definition per declaration. Import cycles
fail before procedure recursion analysis. Preserve core diagnostics and output bytes.

At 817dcae, the scan of 1,170 packages reports overlapping counts of 657 import,
571 qualified type, 430 indirect or qualified call, 267 directive and 195 suffix
refusals. These are diagnostic categories, not a forecast of newly accepted packages.

* `ir/frontend.odin:130-166,236-265,276-316` sorts non-test files, hashes before
  selection and rejects recognized suffixes and build lines. Its list omits unix.
* `ir/frontend.odin:378-381,453-465,535-568` strips directories, assumes one package
  and admits only advanced annotation import `raven:spec`. Lines 706 and 858-859
  ignore private visibility and refuse selector types respectively.
* `ir/lower.odin:491-499,521-546,855-890` uses bare constant names, enum/field
  selectors and identifier callees. `ir/eval.odin:418-430` already calls by IR name.
* `ir/backend_gate.odin:49-61` detects features structurally. Scalar imports alone
  would miss `--native` at `ir/cmd/main.odin:552-560`. Both vector loops enumerate
  all procedures (`ir/vectors_quint.odin:231`, `ir/vectors_lean.odin:64,202`).
  `ir/vectors_native.odin:109-113,149-175,287-297` assumes a single import p.
* `cli/ir.odin:311-335` runs the compiler first. Native errors can mask worker
  refusals. `ir/ir_test.odin:793` and `ir/adv_tests/stage10_test.odin:229` protect
  existing refusals. `mise.toml:63-68,133-136,349-367` provides prepared tools and suites.

Compiler probes with dev-2026-12 (709b1cf), using a different undeclared symbol per
file, selected darwin, arm64, darwin_arm64, !windows and both spellings of
`amd64, arm64` on Darwin arm64. They excluded linux, amd64, darwin_amd64 and
linux_arm64. A bare `amd64 arm64` and `#+build unix` gave syntax errors.
**Suffix exception** — both native and Windows amd64 target checks included
`a_unix.odin`. Treat unix as matching Unix hosts and refuse it on non-Unix
hosts with a compiler parity diagnostic until native Odin excludes it there.
Never silently omit code the compiler includes. `-file` included a linux suffix
on Darwin and honored a windows directive. Keep these cases separate.

## User journey and API

Run from the project root. With a directory `app` importing `"../math"`, run
`raven-ir check --fragment=advanced app`, then `obligations`, `dump`,
`extract-quint` and `extract-lean` with the same flag and operand, using `-o FILE`
for extraction. Check freshness with `check-quint` and `check-lean` against
those files. Use `quint-vectors` or `lean-vectors` with `--seed 7 --count 8`,
`--native PREFIX --native-import ../app` and a driver directory beside app.
The entry name and public procedure spellings remain stable. Compiler checking
stays enabled. The worker's containment guarantee applies to its own file reads,
not the compiler subprocess that precedes it.

No new public procedure, flag, environment setting or package. Preserve
`load_path :: proc(path: string, opts := Options{}, backing := context.allocator) -> ^Module`,
`load_source :: proc(name, src: string, opts := Options{}, backing := context.allocator) -> ^Module`
and `load_files :: proc(inputs: []Source_File, opts: Options, backing: mem.Allocator) -> ^Module`.
Only advanced directory load_path follows local imports. In-memory inputs use
directory selection by basename without filesystem access. Explicit single-file
load_path ignores suffixes like -file. All modes retain their existing spec rules.
Use module_ok and destroy_module on every outcome.

## Selection and graph

Keep private helpers in ir. Keep ir/kernel free of IO and keep subprocesses in
the existing CLI and tests. No dependency on orchestration from ir.

* In `ir/build_tags.odin`, return Refuse (zero), Include or Skip plus source line
  and reason. Pass target OS and arch explicitly to pure helpers, derived once
  from ODIN_OS and ODIN_ARCH. Support darwin/linux/windows and amd64/arm64,
  matching final _os, _arch and _os_arch exactly on the stem. Handle _unix as
  above. Leave ordinary names alone. Refuse unsupported known target suffixes
  (retain BUILD_SUFFIXES), reversed pairs, repeated axes and ambiguous combinations.
  Do not guess from arbitrary underscores. Continue excluding _test.odin.
* Scan the header before parsing, handling BOM, CRLF, whitespace, line and nested
  block comments. Recognize the package token outside comments. Accept one
  `#+build` line of comma-separated alternatives, each one supported target
  word optionally prefixed with !. Trim horizontal space around each alternative.
  Validate the entire list before OR, then AND with suffix selection. Refuse
  empty items, unknown tags, multiple lines, compound terms, malformed headers
  and unsupported selection directives with E_UNSUPPORTED_SYNTAX at the line.
  No body parse or import traversal for Skip. Refuse an empty selected package
  with E_IO. Keep the old core path, including its ordering and diagnostics.
* In `ir/pkg_imports.odin`, use canonical working directory as workspace boundary
  when it contains the entry, otherwise the canonical entry directory itself.
  Use component comparisons, never string prefix. Resolve each ordinary quoted
  relative path from its declaring directory, allowing . and .. inside the boundary.
  Reject escapes at each step, links in dependency paths or selected source files,
  absolute/drive paths, escapes in literals, backslashes, NUL, collection names,
  reserved vendor trees and non-directories. Check before reading. Require stable
  on-disk inputs. Use directory identity to catch case aliases or refuse ambiguity.
* Visit sorted files and imports in source order by depth-first traversal. Key
  packages by canonical directory. Unseen becomes Visiting before descent, Done
  only after all children succeed. Visiting gives E_IMPORT at the closing edge
  with the relative cycle chain. Reuse Done. Bound depth at 64 with explicit
  refusal. Parse once with parse_one, require one declared package name per node.
  Use root-relative slash labels such as ../math/types.odin for spans and hashes,
  retaining root basenames and distinguishing same-basename dependencies.
  Reject unsafe filename characters that could inject generated comments.
  Populate m.files once per selected file in deterministic dependency-first order.
* Bind imports per file, defaulting to the declared package name or an explicit
  identifier alias. Reject duplicate bindings, blank, using, attributes, and
  conflicting package declarations. Preserve the exact raven:spec exception
  and restrict its annotations to importing files in graphs. Refuse core:os,
  core:sys/*, all other collections and unresolved imports with E_IMPORT naming
  the path and reason. Preserve E_FOREIGN and E_GLOBAL_VAR. IO failures give
  E_IO at the failing path. Never fall back to an unresolved local name.

## Linking into the existing Module

Use one Ctx, one AST arena and a package table with a separate by_name map per
package. Store the declaring package and file on Entry. Collect the whole graph
before the reservation at frontend.odin:470-478. Use dependency-first entries.
Switch and restore the active lookup map and file on collection, classification,
entry resolution, signature and body lowering, including nested resolution.
Keep the entry package as m.package_name. Run lines 480-526 once over all entries.
For graphs reject generic declarations explicitly this pass to avoid sharing the
single-package instance cache. Standalone generic behavior stays intact.

Use the source name as the package-local map key. Use `RvnDep<N>_<name>` as
Entry.name for dependency N (one-based postorder). Reserve RvnDep in graphs
against user declarations and locals. Reject backend name collisions. Store
module-owned origin data keyed by IR name (relative package directory, source
name, visibility and package index). Never identify ownership by parsing a name.
Keep private declarations internal, reject access across packages and refuse
file-private variants unless file visibility is enforced. Refuse imported
state updates, pointer parameters and mutable slice effects after mode analysis,
including unused helpers. Preserve the root's existing state and borrow checks.

Share a qualified lookup helper for period selectors with an unshadowed alias.
Check locals and substitutions first. A bound alias with no accessible member
fails at that selector. Reuse resolve_entry for structs, enums, aliases and
constants, and lower_pure_call for procedures. Handle `T :: pkg.Type` versus
`K :: pkg.CONST` during classification before the Ident assertion at
frontend.odin:953. Support pkg.Type in signatures, fields and compound literals.
Route pkg.Enum.Member through enum_member. Leave ordinary fields intact.
Use entry.name for all Const_Ref nodes and pd.name for calls, including bare
references within dependencies. Preserve original source positions.

Make probe_advanced return advanced for linked modules so scalar imports also use
the advanced emitters and vectors. Keep emitted dependency definitions and source
hashes in both backends (emit_quint.odin:2107, emit_lean_adv.odin:2233).
Generate test vectors only for public root procedures in graphs, exercising
dependencies through them. For native type literals, map imported struct and
enum names back to their source spelling with deterministic aliases dN. Emit
needed imports in index order relative to --native-import plus the stored
directory, normalizing components and preserving the root p import. Refuse
unrepresentable paths or inaccessible types before publishing any output.
No changes to evaluation, arithmetic, fault propagation or IR node kinds.

## Ownership and failure

Use the existing load_files allocation path with a private optional directory
context. Keep the discovery buffers and syntax nodes alive through lowering,
then release their gated arenas. Allocate stable nodes individually, reacquire
array/map elements after growth. Clone surviving names, origins, file hashes
and diagnostics into m.alloc. Never retain AST, temp or directory-entry borrows.
Document each pointer owner with `// lifetime:`. Check every handle, allocation,
reserve, insertion, append count, read and close. Guard size arithmetic. On
failure set refusal independently of diagnostic allocation, stop analysis and
return a destroyable rejected module or the immutable sentinel. No named-result
cleanup in defer. No threads or global caches. Follow existing extraction gates
for native metadata and rollback. Test allocation failures through public load_path.

## Acceptance and controls

Add `tests/ir_imports.py` with stdlib argv calls and unique scratch under .raven.
Reuse test:prepare tools. Limit the driver to 110 seconds total with remaining-time
timeouts, reap processes, record elapsed time and require the task under 120 s.
Add "test:ir-imports" to [tasks.test] depends. Insert exactly

```toml
[tasks."test:ir-imports"]
description = "Check native file selection and pure local imports across IR, Quint, Lean and Odin"
depends = ["test:prepare"]
run = "python -B tests/ir_imports.py"
```

* Generate a diamond app → left/right → shared, with same-basename files, aliases,
  identical helper names, and shared.Box holding x: u8. shared exports K = u8(3)
  and get(b: Box) returning b.x. left adds shared.K, right adds u8(5) to get(b).
  Root score(b: shared.Box) returns left.f(b) + right.f(b), using wrapping mode.
  Include a scalar wrapper, a qualified alias, a local field and a constant read.
  Independently expect (2x + 8) mod 256, hence 8, 10, 0, 6 for 0, 1, 124, 255.
  Assert one shared definition, separate helpers and correct spans in dump.
* Run compiler-first check and obligations. Extract both, check freshness, run
  generated vectors with real Quint Rust tests and Lean (compile the import first).
  Add independent Quint assertions and Lean #guards for the four wrapper results.
  Check then build one generated Odin driver with -o:none, run `all`, require
  nonempty exact indexed R: rows matching evaluator .expected and fixed answers
  via zero-argument root probes. Require no faults. This tests existing wrapping
  semantics on four points plus sampled vectors. No new arithmetic theorem or
  state protocol. Veil and existing kernel proofs stay unchanged. No claim of
  proof of the loader or equivalence for all inputs.
* Select complementary native OS and arch files and directives in root and leaf.
  Put unsupported bodies and a cycle in inactive files. Verify selected hashes,
  unchanged output after editing a skipped body, and byte equality after relocation.
  Cover comments, negation, commas, paired suffixes, unix, all-skipped and -file.
  Exercise synthetic target rows in `ir/build_tags_test.odin` including Windows.
* Require worker code and span independently of compiler rejection (scope
  RAVEN_IR_NO_ODIN_CHECK=1 to negative subprocesses). Cover self and indirect
  cycles, missing and escaped paths, symlinks, alias leakage, private references,
  unknown members, globals, imported mutation, foreign, vendor, core:os, core:sys,
  malformed and unknown tags even after a true alternative. Assert no outputs.
  Recheck core build and import refusals and existing spec acceptance.
* Control 1 — change shared.K from 3 to 4. Both old freshness checks must fail
  before regeneration. Fresh native and evaluator results at zero must become 9.
  Unchanged independent Quint and Lean assertions for 8 must fail at that case.
* Control 2 — invert the guard excluding a dependency file containing core:os.
  Require E_IMPORT at that file instead of a clean graph. Restore and rerun.
  Only intended differences count. Reject crashes, timeouts and tool errors.

## Implementation order

1. Pin compiler selection cases and negative diagnostics in the new tests.
2. Add build_tags and route advanced selection before hashing and parsing.
3. Add pkg_imports and graph loading, stable labels and ownership failure tests.
4. Add private scope helpers in `ir/pkg_scope.odin`, origin storage in `ir/types.odin`
   and narrow collection, resolution and selector hooks in frontend, lower and advanced.
5. Update backend_gate and the three vectors files. Exercise the diamond and controls.
6. Wire mise, run the required prebuild after every edit and safety checker,
   then time the new task and run the repository suites. Record actual results
   and gaps separately. Keep generated products out of source control.

Deferred work includes cross-target CLI selection, general build expressions,
collection resolution, imported generics, and writable imported APIs.

## Gekko gaps

None identified. This slice touches no UI or native rendering primitives.
No shared application code was inspected for duplication.

## Implementation status

| Scope | Status |
|---|---|
| Native build selection | Implemented for advanced loads. Compiler-first fixtures cover active and inactive files, directives, and explicit-file selection. Windows selection is exercised with synthetic target rows. |
| Pure local packages | Implemented with dependency-first linking and file-scoped imports. The diamond fixture and refusal cases cover name resolution, visibility, containment, cycles, and effect checks. |
| Quint, Lean, and native evaluation | The diamond fixture passes generated vectors and independent checks. Both source controls fail at their intended check and the restored graph matches the original extractions. |

The [parity plan](../../impl-plans/parity.md) records measured coverage and the
remaining platform and semantic gaps.
