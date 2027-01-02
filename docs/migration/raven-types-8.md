# Phase 8 — curated pure standard library calls

## Evidence and user journey

At c2487ce4de67 the post-phase-7 scan covers 1,170 packages. Import diagnostic groups
include mem 189, runtime 111, math 70, strings 49, intrinsics 41, utf_ 36 and slice 19.
These are opportunities to resolve individual calls. The scan supplies neither member usage
nor a projected package pass rate. It replaces digit runs with underscores, including in
the 46 sha_ diagnostics. The pinned compiler ships core:crypto/sha2 and sha3, with no
core:crypto/sha256 directory. The internal source fingerprint at ir/frontend.odin:379-386
does not implement an imported hash operation.

* ir/pkg_imports.odin:318-325,454-485,493-518 handles the spec import and otherwise
  requires a relative directory. The colon fails the component check before symbol lookup.
* ir/frontend.odin:362-370,703-711,729-745 routes direct advanced files and source
  buffers through a separate spec-only collector. Core rejects ordinary imports there.
* ir/pkg_scope.odin:103-145 resolves unshadowed aliases to package entries.
  ir/lower.odin:1070-1102 expects a procedure or conversion. ir/advanced.odin:236-246
  also resolves qualified calls in statement position. A path exception alone is insufficient.
* ir/value_types.odin:6-16 already models LP64 int and uint. ir/collections_bytes.odin:8-40,121-133
  already stores a byte count and 32 bytes. ir/realworld_lower.odin:100-115 supports
  bounded equality of local arrays. Reuse these limits and the existing checks.
* tests/ir_imports.py:146-202 exercises extraction, freshness, vectors and native execution.
  Lines 301-304 protect OS, system and foreign refusals. tests/ir_collections.py:26-55
  distinguishes concrete results from traps. Neither suite specifies curated call semantics.

A user writes `import m "core:mem"` and
`round_up :: proc(x: uint) -> uint { return m.align_forward_uint(x, 8) }`.
Run `raven-ir check --fragment=advanced PACKAGE` with native checking enabled, then
`raven-ir obligations --fragment=advanced PACKAGE`. Use identical fragment and target
options for dump, bounds, extract-quint, extract-lean, check-quint, check-lean,
quint-vectors and lean-vectors. A supported call yields ordinary typed expressions.
Changing the member to an unmodelled one stops extraction at its source location.

## Public contract

No new options, exports, IR variants, dependencies or output formats. Keep
`ir.load_path(path, opts, backing)` and existing source loaders unchanged in signature.
Only advanced accepts the following exact paths and direct, positional, value-returning calls.
Default aliases are the final path components. Ordinary explicit identifier aliases work.
The table is exhaustive. No imported type, constant, re-export or procedure value qualifies.

| Import | Members and accepted signatures | Restrictions |
| --- | --- | --- |
| core:mem and base:runtime | align_forward_int(int,int) → int, align_forward_uint(uint,uint) → uint | LP64, second argument a positive decimal power-of-two literal through 4096 |
| core:math | floor_div(T,T) → T, floor_mod(T,T) → T | T exactly u8, u16 or u32, same typed operands |
| base:intrinsics | count_ones(u8) → u8, byte_swap(u16) → u16 | unsigned scalar only |
| core:slice | contains([]u8,u8) → bool, equal([]u8,[]u8) → bool | full views a[:] of addressable local [N]u8, 1 ≤ N ≤ 16 per view |
| core:strings | has_prefix(string,string) → bool, has_suffix(string,string) → bool | first a bounded local string, second a literal |
| core:unicode/utf8 | rune_count_in_string(string) → int | valid UTF-8 literal only, LP64 |

Use plain initialized local identifiers (including scalar parameters) for scalar data
operands. Require exact nominal types, excluding distinct wrappers. Allow parentheses.
Exclude array parameters from view bases. A compiler-only probe on the pinned toolchain
rejected slicing by-value array parameters and accepted local copies with all table calls.
Require both string literals and local string values to fit the existing 32-byte representation.
Reject named, spread, optional or indirect calls, calls inside arguments and unsupported overloads.
These restrictions bound expansion and ensure repeated reads are effect-free and total.

## Binding and refusal invariants

Keep implementation private to package ir. The CLI and native drivers consume the same
module as before. No changes to ir/kernel, the scheduler, generated files or vendor code.

* Add ir/stdlib_imports.odin with private Stdlib_Package enum (zero Invalid), exact
  ordinary quoted token lookup, member table keyed by package and spelling, and binding
  helper returning handled and success separately. Never trim, normalize or prefix-match
  a collection path. Unknown collections take E_IMPORT, including unused imports.
* Add a zero-default stdlib tag to Package_Node. Store a tagged syntax-arena placeholder
  only in Package_File.imports. Reuse binding validation and insertion verification.
  Never visit, hash, order, link, enumerate or generate native imports for placeholders.
  Keep real local packages with the same basename distinct. Preserve workspace checks.
* Hook bind_package_import after binding syntax validation and before resolve_package_path.
  Share the stdlib binder with collect_import for direct advanced inputs only.
  Check duplicates against spec in both orders and other aliases. Retain direct input
  restrictions on relative imports. Reject using, blank, attributed and duplicate bindings.
  Preserve selected-file filtering and file-local lookup across dependencies and instances.
* Resolve through unshadowed_package_alias before qualified_entry in lower_call.
  Once tagged, consume success or failure without fallback. A local or generic binding
  wins over an alias. Leave ordinary field access intact. In qualified_entry reject any
  remaining tagged selector with E_IMPORT, including type, value and discarded calls.
  Unknown member or invalid call shape gets E_UNKNOWN_CALL at the call. Include path
  and member. Preserve more specific operand errors and avoid secondary lookup errors.
* Audit selected files for uses that normal lowering skips, including unused generic bodies.
  Use a syntax-arena set of selector positions consumed by successful stdlib lowering.
  After lower_entries on both paths, walk files with ast.walk (ir/ptr_calls.odin:256-257).
  Reject unconsumed selectors rooted at a stdlib alias with E_IMPORT. Exempt proven local
  field uses by recording shadow resolution too. Conservatively refuse ambiguous skipped
  uses, including inactive branches inside selected files. Never walk excluded files.
  Reject nested imports that bypass top-level binding. Require at least one modelled
  use per stdlib binding. Skip the audit after prior errors to preserve the first diagnostic.
* Foreign imports and blocks retain E_FOREIGN (tests/ir_memory.py:71 and
  tests/ir_imports.py:304). Collection imports for FFI get E_IMPORT. Never suppress an
  existing raw pointer, cast, borrow, effect, file selection or native compiler check.

## Semantics and ownership

Add ir/stdlib_lower.odin for dispatch and scalar expansions and ir/stdlib_bytes.odin for
views and text. Set m.value_extensions on success so scalar-only modules also use
advanced fault results (ir/backend_gate.odin:56). Use existing lower_expr, types_equal,
word_type, new_expr and build_binary, keeping the call span on generated operations.
Check every intermediate before dereferencing. Do not evaluate arguments by running
the imported library in the translator. The following equations define the contract.

1. Alignment is the least multiple at or above the mathematical input, reduced modulo
   2^64 and interpreted in the result type. Form a typed mask a−1 after validation.
   Emit a Binary .Add with explicit .Wrap followed by .Bit_And_Not with the mask.
   Caller checked mode must not change library arithmetic. This matches the unsigned
   implementation and signed reinterpretation in base/runtime/internal.odin:39-48
   and the aliases in core/mem/mem.odin:517,528. Never round via host signed overflow.
2. For unsigned inputs the signed correction in core/math/math.odin:1079-1099 cannot
   fire. Emit .Div or .Rem with the normal Div_By_Zero guard and Div_Nonzero obligation
   (ir/lower.odin:948-955, ir/checks.odin:271-276). A zero divisor faults at the call.
3. Sum eight masked single bits in u8 for count_ones. Swap a u16 by combining its
   low byte shifted left eight and high byte shifted right eight. Use typed shifts,
   in-range counts, and ordinary guard generation. No host-endian dependence.
4. Validate the full slice syntax and existing read/borrow permissions before using
   the local array expression. No escaping view or mutation. Expand contains into a
   balanced OR of checked constant-index equalities. For equal, unequal lengths yield
   false after checking both bases. Otherwise reuse lower_value_equality on the arrays.
5. Decode literals via collection_text and check lengths before indexing. Empty affix
   succeeds. Guard remaining comparisons by short-circuit n ≥ k. Compare bytes at i
   for prefix and (n−k)+i for suffix, 0 ≤ i < k. Use collection_byte_part for count
   and fixed bytes, collection_field and collection_at for variable positions, all
   indices u32. Embedded NUL is data. Never inspect padding or subtract before the guard.
   Validate UTF-8 before counting non-continuation bytes into a typed int literal.
   Reject malformed input rather than guessing decoder recovery.
6. Existing evaluator and emitters execute these nodes (ir/eval.odin:571-630,
   ir/emit_quint.odin:768-779,811-851, ir/emit_lean_adv.odin:780-800,838-870).
   Preserve fault order, short circuit and caller rollback. Add no backend shortcuts.

The syntax arena owns placeholders, aliases, AST references and use records until load
returns. The module arena owns all surviving expressions, spans and interned strings.
Borrow decoded text only during expansion. Follow the existing module destruction path.
Use // lifetime: comments naming pointer owners. Check allocation, growth, insertion
and conversion before use, reacquire after growth, set m.refused on failure and publish
no partial result. Never clean up or assign a named result in defer. No threads or handles
in lowering. Exercise allocation refusal on the new paths with the existing failing allocator.

## Acceptance and independent oracles

Add tests/ir_stdlib.py using mise Python 3.13, standard library, argv arrays and foreground
children. Use one compact advanced fixture with scalar public wrappers, local arrays and
strings, an aliased dependency and zero-argument witnesses under a unique .raven directory.
Use separate quotient and remainder wrappers taking only x, each with a typed local
divisor initialized to 3. Use fixed nonzero divisors or guard y=0 before calling in
all public native vector targets. Use zero-argument functions for fixed endpoint cases
so generated driver.expected rows expose evaluator answers for independent comparison.
Keep compiler checking on for positives. Check each native package before building once
with -o:none for execution. Reuse tests/ir_imports.py:146-202 patterns, seed 7, count 8.
Require nonempty identical expected streams, exact native rows, and executed Quint Rust
tests and Lean vectors for every wrapper. Check names and counts. Independently assert
the following concrete rows in all four executions, including faults where defined.

* Exercise both alignment names through both imports. For a=8 expect 0→0, 8→8,
  9→16, −9→−8, max uint→0 and max int→min int. Also check 1 and 4096 alignments,
  checked callers and LP64 metadata. Compute the oracle by ceiling division and reduction.
* For each unsigned width compare with Python divmod, including 0/1, 7/3, max/2 and
  max/max. Check both zero-divisor faults, span, obligations, a skipped fault under false
  AND and unchanged caller state on fault. Keep zero away from native division since
  it lacks a portable result. In a separate fault-only package use
a local zero divisor and generate evaluator expectations via quint-vectors without
--native. Check the exact fault independently in both extracted languages.
* Compare count with int.bit_count for 0, 1, 0x81, 0x55, 255. Compare swap with reversed
  bytes for 0, 0x1234, 0x8000, 65535. Check first, last, absent and repeated bytes
  in views, identical arrays, unequal lengths and a last-byte mismatch at length 16.
* Use Python bytes.startswith and endswith for empty, longer, exact, NUL, multibyte,
  32-byte and mismatching affixes. Count Unicode scalars with Python len on decoded
  text for empty, ASCII, a combining sequence and a four-byte scalar. Refuse 33 bytes.
* Inspect dump for ordinary nodes, file list, canonical origins and no synthetic imports.
  Cover direct file, directory, dependency, renamed aliases, per-file alias reuse, a
  shadowing field and a local package called math. Check both freshness commands on
  clean output and reject stale output after a semantic edit before re-extracting.
* Run isolated worker negatives with compiler bypass only to expose IR diagnostics.
  Require exit 1, code, file, line and offending name. Cover core, unused supported
  import, unknown member per path, mixed good/bad uses, skipped generic, type/value
  capture, spec collision, alias leakage, using, blank, raw spelling, path lookalikes,
  core:os, core:sys/posix, core:c, core:fmt, core:encoding/json, both hash spellings,
  foreign, rawptr, transmute, slice_to_bytes, allocator access, atomics, floats,
  signed division, invalid alignments 0/3/8192/variable, partial slices and bad UTF-8.
  No extraction or vectors may succeed for a rejected module.

Keep handwritten contracts separate from extraction. Prove in Lean the u8 quotient
and remainder at divisor 3 for all inputs against Nat division and remainder, and the
zero-divisor error and rollback witnesses. Audit axioms. In Quint test the same laws
on {0,1,2,3,7,254,255} with Rust. Use Veil for a tiny one-step harness choosing
7 or 8 and storing quotient and remainder, with invariant 3q+r=x and 0≤r<3 after
the step. Require a reachable step. No new concurrency model. Proofs cover emitted
text, Veil covers this finite harness, native comparisons sample compiler behavior.

Run a passing baseline first. Mutate only scratch Odin copies, once per unique anchor.
Change the quotient wrapper from floor_div to floor_mod (7 gives 1 instead of 2)
and separately change the remainder divisor from 3 to 2 (8 gives 0 instead of 2).
Require changed evaluator and native rows, failure of the unchanged named Quint tests,
Veil invariant and Lean theorems quotient_three or remainder_three respectively.
Require successful extraction and compilation of each mutant model before judging
contract failures. Reject unrelated errors, missing cases, timeouts and surviving mutants.
Log argv, durations, complete output and exit status. Keep the task under 120 seconds
including controls. Batch cases and reuse prepared tools. Measure before claiming success.

## Deliberately open

Allocator and location types need an explicit observable representation. Raw memory,
copy, zero, compare, fill, reverse and atomics need alias, lifetime or schedule contracts.
Keep these refused along with other widths, signed math, floats, dynamic alignment,
additional bit operations, general slices, index_byte, string comparison and dynamic UTF-8.
Defer hashing until an exact pinned entry point and digest observations are specified.
Any future abstract hash must preserve equal-input determinism and expose collision
freedom as an explicit assumption in obligations. No such assumption enters this slice.

## Gekko gaps

None. This compiler change requires no platform primitives or cross-application code.

## Task and implementation order

Insert the following in mise.toml and append "test:ir-stdlib" to [tasks.test] depends.

```toml
[tasks."test:ir-stdlib"]
description = "Check curated advanced standard library calls across IR, Quint, Lean and native Odin"
depends = ["test:prepare"]
run = "python -B tests/ir_stdlib.py"
```

1. Add the driver, fixtures, independent expectations and task. Confirm a valid call
   initially fails at the collection import. Keep existing refusal suites unchanged.
2. Add the table, placeholder and audit in ir/stdlib_imports.odin. Wire ir/pkg_imports.odin,
   ir/frontend.odin and ir/pkg_scope.odin as above. Test both loader paths and collisions.
3. Add the single expression dispatch in ir/lower.odin and scalar expansions. Check
   typed dump, guards, obligations and four-way scalar witnesses before adding views.
4. Implement ir/stdlib_bytes.odin. Test addressability, borrowing, short circuit and
   refusal paths. Run allocation checks and verify package boundaries.
5. Run freshness, independent contracts, both mutants, timed mise run test:ir-stdlib
   and mise run test. Record complete logs, statuses, measured duration and gaps.

The implemented affix expansion groups long comparisons into internal IR helpers of
four bytes. Each helper shares the source call's span and keeps ordinary bounds checks.
The Quint vector runner extracts source partitions and requires their complete assertion
groups to match the directory vectors before running them with the Rust backend. This
keeps Quint type inference within the focused task's time budget.
