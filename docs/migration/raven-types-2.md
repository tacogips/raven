# Bounded values in the advanced Odin fragment

## Decision and evidence

Review invariant before coding. For every accepted program and input, up to the first
failed guard, each live local denotes the same observable value as checked native
Odin under successful allocation. On success compare the result and all writes.
On failure preserve the first fault kind and span and commit no caller writes.
Capacity is a verification limit. Ordinary Odin can grow past it. Compare those
edges with an independent bounded native oracle and separately run the original
source to demonstrate growth. Never claim a native trap for a model limit.

At 817dcae, the earlier scan counted string type errors in 575 packages,
dynamic arrays in 333, slice fields/elements in 239 and unions in 46.
These overlap and do not measure acceptance. Map frequency is unknown.
Current blockers and reuse points follow.

- ir/frontend.odin:631,769,838–843,887 reject unions, strings, dynamic arrays,
  maps and slice fields. Keep the raw union rejection at 1038.
- ir/lower.odin:363–366,440–445,849–852,925,1396–1397,1431 reject literals,
  optional operators, assertions, container calls, type switches and pair bindings.
  ir/advanced.odin:49,92,136–142 restrict indexing, slicing and converted len.
- ir/types.odin:201–219 has arrays and borrowed slices. ir/eval.odin:25–48
  shares slice storage. ir/checks.odin:421,450 forbids storing such views.
  ir/adv_tests/stage10_test.odin:702 and tests/adv_corpus/stage14/negative/
  neg_{dyn_array,map,slice_in_struct}.odin require the unbounded refusals.
- ir/backend_gate.odin:49 selects advanced output by constructs. ir/cmd/main.odin:555
  requires advanced detection for native generation. ir/vectors_native.odin:128,340
  distinguishes traps from model faults. ir/vectors_lean.odin:50–66 and
  ir/vectors_quint.odin:3–9 use evaluator expectations, so agreement alone
  cannot detect shared lowering bugs.
- Compiler-only probes accepted assertion and lookup or_return in bool procedures,
  single-member o.? or_else and o.? or_return, and constant string addition.
  Bare o or_else and runtime string addition failed. No behavior inferred from checks.

## User journey and public surface

Write ordinary Odin with a scalar entry point. For example,

```odin
package sample
pick :: proc(k: u8) -> u8 {
    m := make(map[u8]u8, 4)
    m[2] = 7
    v := m[k] or_else 9
    delete(m)
    return v
}
```

Run mise run build:cli once. Run odin check PACKAGE -vet -no-entry-point,
then raven-ir check, dump and obligations with --fragment=advanced PACKAGE.
Use extract-quint and extract-lean with the same flag and -o FILE, then
check-quint and check-lean against those files. Use quint-vectors and lean-vectors
with --seed 3 --count 8 --native PREFIX --native-import PATH and distinct -o files.
Expect pick(2) = 7 and pick(0) = 9. Diagnostics retain file, line and column.

Keep Options{fragment = .Advanced}, load_path, load_source, call_proc,
extract_quint, extract_lean and vector signatures unchanged. No flags, attributes,
imports or new spec syntax. Add Fault_Kind.Type_Assertion and .Capacity_Exceeded
at the end. Add Obligation_Kind.Tag_Matches and .Capacity_Available.
Use existing Index_OOB, Slice_OOB and their obligations for logical bounds.
Core and unaffected advanced dumps, generated text and diagnostics stay byte stable.

## Accepted forms and representation

Keep the first implementation local to procedures. Inputs, outputs and mutable
state retain existing types. All new values can be observed through scalar results
and existing state fields. Require direct non-generic code for new forms.
Use bool and fixed-width integer scalars as payloads and elements, integer keys.
Do not admit nested containers, user overloads or shadowed builtins by spelling.
Use ordinary typed locals, Struct_Lit, Field_Read, fixed arrays, place assignments,
If_Stmt and Return_Stmt. Keep source type identity in private frontend descriptors.
Never let source code name generated fields, forge records or mix representations.
Reserve fresh internal names after checking all source and backend names.

- Named U :: union {u8, bool} and union #no_nil with 1–8 distinct alternatives.
  Store tag u8 and one zero-initialized slot per alternative. Tag 0 means nil,
  1..N follow source order. Default nilable to nil. Require explicit initialization
  of #no_nil. Accept u: U = u8(7), reassignment from an exact member, same-U
  copies and nil for nilable U. Clear inactive slots. Reject ambiguous coercions.
  Lower switch v in u on a snapshot to disjoint tag tests with scoped typed
  bindings, nil arm and optional default. Require full coverage or default,
  reject duplicates, multi-type arms, binding writes and switch-targeted breaks.
  Reject use of v in nil/default arms. Preserve return analysis for exhaustive arms.
- u.(T) requires a matching tag or Type_Assertion. v, ok := u.(T) gives zero,false
  on mismatch. Support the same fresh pair declaration for m[k]. Accept optional
  assertion, single-member u.? and map lookup as left operands of or_else and
  or_return in fresh local initializers. Evaluate once, lower fallback only in
  the miss branch. On miss or_return returns false from a bool procedure,
  including earlier writes. It is a normal return. No general tuple machinery.
- Local string, inferred or explicit, immutable bytes in a record with u32 length
  and [32]u8, zero tail. Decode quoted and raw literals using Odin literal rules,
  including embedded zero and byte escapes. Rune literals denote one Unicode scalar,
  range-check in integer context and use i32 for rune. Fold literal + literal
  after decoding, reject >32 bytes with E_STRING. No runtime +. Compare == and !=
  by length and active bytes. s[i] yields u8. s[lo:hi] copies exactly that byte
  range including partial UTF-8. No normalization, terminator or byte writes.
- a := make([dynamic]T, 0, C) and m := make(map[K]V, C) require literal C in
  1..8. The source reserve doubles as the explicit verification bound. Reject
  omitted, zero, variable or larger bounds with E_DYN_ARRAY or E_MAP. Recognize
  only these constructors and delete(local) for cleanup. Enforce single ownership,
  no reassignment, copies, escapes, use after delete or double delete. Require
  construction and cleanup in the same straight-line scope with no intervening
  exit bypassing cleanup. For map or_return only, allow the implicit miss exit
  with a single live map and documented per-call arena ownership. Require
  delete on success. In native drivers install a fresh arena around each such
  call, restore context and release it on both paths. No allocator observation.
- Array record has n: u32 and [C]T with zero tail. append(&a,x) as a statement
  requires n<C, writes slot n then increments. x := pop(&a) checks n>0, returns
  the old last item and clears its slot. ordered_remove(&a,i) shifts the suffix
  left, unordered_remove(&a,i) fills from last. Both clear last and decrement.
  Support a[i] read/write, transient read-only a[lo:hi] for len/index, and
  clear(&a) resetting length and slots. K(cap(a)) yields C even after clear.
- Map record has n: u32 and parallel [C] keys and values. Search active slots
  in increasing order. Unique keys, no iteration or representation equality.
  m[k] yields zero on absence. m[k] = v replaces even at capacity, otherwise
  appends only if n<C. delete_key(&m,k) on a hit moves last into its slot,
  clears last and decrements, on miss does nothing. clear(&m) resets all slots.
  Operations are independent of insertion order at the observable boundary.
- Permit a direct []T field only in a named local record in a package declaring
  RAVEN_SLICE_CAP :: u32(4) (ordinary constant, literal 1..8). Require a full
  literal such as b := Box{xs = a[lo:hi]} from a local [N]T with N<=cap.
  Lower to a length and zero-padded [cap]T snapshot. Freeze the entire owner
  for the rest of its lexical scope, including writes via calls or aliases.
  Require same straight-line scope, no prior outstanding borrow, no field writes,
  copying, returning, storing or passing the record or view. Allow field len,
  indexing and transient reslicing. Keep array-of-slice and unmarked field errors.
- K(len(x)) for all sequences and maps follows existing explicit conversions.
  Check signed lower bounds and wide upper bounds before narrowing. Use half-open
  ranges with omitted ends defaulting to 0 and n. Require 0<=lo<=hi<=n and
  0<=i<n before access. Never test against padded storage length. Check n>0
  before n-1. Empty pop and invalid remove give Index_OOB. Use u32 internally.

## Implementation boundaries and failure paths

Stay in package ir per ODIN-PACKAGES.md. Keep ir/kernel, CLI, replay, formal
and dependencies unchanged. Put private helpers in ir/collections_{types,lower,
union,bytes,array,map,views,guards,eval,quint,lean,vectors}.odin. Split by operation
where needed. No second interpreter. Reuse JSON builtin serialization at
ir/json.odin:641 and existing walkers. Keep hooks small and advanced-only.

1. In frontend.odin collect union headers and the optional slice constant before
   resolving fields. Intern layouts once in dependency order before body lowering.
   Preserve old diagnostics on nonmatches. Reject illegal placements even unused.
2. In lower.odin and advanced.odin dispatch recognized forms before generic
   rejections. Use a statement-local prelude for temporaries in source order.
   Restrict operations needing preludes to whole initializers, assignment RHS,
   standalone mutations and return operands. Allow pure scalar subexpressions.
   Never hoist from short circuit, loops or untaken branches. Reject unsupported
   nesting, effectful operands and uncertain aliasing at source. Bind each operand
   once before updates. Unroll finite searches and copies over literal slots.
   For slice fields check owner writes across the entire remaining scope,
   including nested blocks. Reject ambiguous flow joins. Keep borrowed slice
   validation intact by replacing only proven snapshots before validation.
3. Extend Builtin in types.odin with RequireTag, RequireCapacity, RequireIndex,
   RequireSlice. Each takes one bool and yields true or faults at the operation
   span. Bind the result in a fresh local before the guarded operation. In
   checks.odin:242,838 validate shape, walk operands and collect obligations.
   Mark layouts and guards advanced in backend_gate.odin even for union-only code.
   Handle exhaustive switches in lower.odin and emit_lean.odin defensively.
4. Dispatch guards in eval.odin:431, emit_quint.odin:609 and emit_lean_adv.odin:620.
   Preserve operand faults first. Quint uses fseq/fcond and safe dummy indices
   for invalid paths. Lean binds Except before accessing data. Ensure unused
   guard results still propagate faults. Emit new Lean fault constructors only
   for affected modules at emit_lean_adv.odin:2248. Keep state commit centralized.
5. Reuse scalar boundary generation in vectors_quint.odin and vectors_lean.odin.
   Compare exact faults. In vectors_native.odin classify assertion as trap with
   runtime checks enabled. Verify native empty-pop/remove behavior before assigning
   trap status. If a builtin does not trap, use an independent checked native
   fixture for that edge. Never accept a skipped model row as four-way evidence.
6. Keep descriptors in load scratch, durable IR in m.alloc, temporaries in the
   current extraction/evaluation allocator. Document pointer owners with
   // lifetime: comments. Retain IDs across growth, reacquire pointers. Check
   allocations, reserve before publishing, handle partial append and propagate
   refusal through existing gates. Roll back vector marks and publish no partial
   files. Host allocation failure is infrastructure failure. Never free or assign
   named results in defer. No threads. Test each allocation failure and cleanup.

## Acceptance and delivery

7. Add tests/ir_collections.py and tests/ir_collections/ fixtures, plus focused
   ir/adv_tests/collections_test.odin. Use mise Python 3.13 standard library,
   foreground argument arrays, isolated .raven output, checks before builds,
   one -o:none build per executed target and existing check_modes.py policy.
   Keep the prepared task under 120 seconds. Batch one small positive package,
   fixed zero-argument witnesses plus seeded scalar inputs. Require nonempty
   matching vector IDs, inputs, results, final writes and fault kinds. Verify
   each witness against its independent expected row, including the two pair
   components. Require fault rows to leave evaluator state unchanged. Execute
   Quint tests with Rust, compile and run Lean guards and both native drivers.
   Run trap IDs separately and require the intended diagnostic. For capacity
   compare independent native length/membership checks before growth with both
   extractions and evaluator. Pin these independent observations in the driver.
   - nil, false and u8(0) select different arms. Wrong assertion traps, optional
     gives 0,false. Present zero suppresses a dividing-by-zero fallback.
     Missing or_return skips subsequent writes. Test #no_nil first and last.
   - "é\x00" has bytes 195,169,0 and length 3. [1:2] equals "\xa9".
     'é' is 233. "a"+"b" equals "ab". Check empty and out-of-range cuts.
   - Removing index 0 from [2,5,7] gives [5,7] or [7,5]. Pop then gives 7
     or 5. Check indexed overwrite, slice, clear, reuse, full append and empty pop.
   - At C=2 insert 3→0 and 1→4, update 3→8 at full length 2. Missing 2 gives
     0,false. New key 2 faults until deletion. Reverse insertion, delete absent,
     clear and reuse. Check rollback after a preceding state write on each fault.
   - [4,6,8][1:3] stored in a field has length 2 and first element 6.
     Test an empty end view and index equal to logical length.
8. Require stable dump and obligations, core refusals, exact advanced diagnostic
   code and span for each unsupported family above, including indirect owner
   mutation, stale views, invalid tags, overlong literals and unbounded storage.
   Check freshness before regeneration where outputs exist and after extraction.
   In separate Quint and Lean files assert the removal order and full-map update
   laws on these finite witnesses including failure. Prove named Lean theorems
   ordered_head and full_update by reduction with axiom audit. No global proof
   or new transition system. Keep existing Quint, Veil and Lean tooling.
9. Mutate copied Odin only, once each. Replace ordered_remove by unordered_remove
   (head changes 5 to 7) and change update key 3 to 1
   (lookup 3 stays 0 instead of 8). Recheck and re-extract each. Require clean
   baselines then the exact native mismatch, failed independent Quint assertion
   and Lean exit 1 at the corresponding theorem with unchanged proof text.
   Reject timeouts, unrelated failures and surviving mutants. Keep complete logs.
10. Add "test:ir-collections" to [tasks.test] depends in mise.toml and insert

```toml
[tasks."test:ir-collections"]
description = "Compare bounded Odin values across IR, Quint, Lean and native execution"
depends = ["test:prepare"]
run = "python3 -B tests/ir_collections.py"
```

Run the changed-package prebuild after edits, safety check, verify:packages,
verify:tidy, test:ir, test:advanced, test:backends, test:adversarial-frontend,
test:adversarial-advanced, timed test:ir-collections and mise run test.
Record statuses, elapsed time and complete logs. Leave public collection ABI,
general allocation, mutable escaping views and arbitrary optional tuples open.

The implemented check uses 23 procedures and 138 rows per backend with seed 3.
Capacity rows have independent checked native witnesses and native growth
observations. Source mutation controls run with `ODIN_CHECK_CONTROLS=1` or the
release check. The proofs cover fixed witnesses and the tested fault edges.

## Gekko gaps

No graphics or platform primitives are involved. No cross-application duplication
was observed in the inspected IR and test code.
