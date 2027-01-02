# Phase 4 · Shared pointer identity in advanced Raven IR

Design against ca77556. The checks below are acceptance criteria for implementation.

## Evidence and user journey
The earlier 1,170-package scan grouped 182 packages under E_RAW_POINTER and
141 under E_POINTER_FIELD (621 and 432 diagnostics). These groups overlap.
Raw addresses remain outside the model. The counts do not predict new passes.

- `ir/frontend.odin:895-930,1227,1528-1556` rejects pointer fields,
  distinguishes leading struct state and represents other pointer parameters
  by pointees. `ir/borrow_lower.odin:3-16` describes copies and writeback.
  Two copies of one cell would miss a read after a write inside the call.
- `ir/mem_types.odin:12-24` and `ir/mem_lower.odin:143-225,240-299` already
  model scalar new and typed nil. Storage is the declaration local, nil is
  static and lifetime belongs to the owner. `ir/lower.odin:502,1726-1728`
  blocks copying and rebinding. There is no runtime choice of target.
- `ir/eval.odin:706,1083-1098`, `ir/mem_eval.odin:16-54`,
  `ir/emit_quint.odin:1205,2271` and `ir/emit_lean_adv.odin:1279` already
  execute checks and support fault propagation. `ir/checks.odin:296-302`
  derives allocator assumptions. Reuse these paths.
- `tests/ir_memory.py:55-56,71-75` currently requires four newly supported
  programs to fail. `ir/adv_tests/stage13_test.odin:1282-1283` also expects
  rejection of a field declaration and a zero-initialized pointer.

A user creates two nodes, sets next and val, selects a target in an if,
passes the same pointer twice to a helper, then frees each allocation once.
After `mise run build:cli`, run `bin/raven-ir check --fragment=advanced PKG`
with native checking enabled. Use `obligations` and `dump` with the same
arguments to inspect guarded accesses and their source spans. Use
`extract-quint` and `extract-lean` with the same package, fragment and
module names used by freshness and vector commands. A successful check
admits the program. A failed lifetime condition still needs a proof or fix.

## Boundary and public API
Keep one implementation in package ir, consuming ir/kernel unchanged.
Keep ir/cmd as the IO adapter (`ir/cmd/main.odin:90-94,129,155`).
No new imports across package boundaries, exported symbols, flags, fault
tags, obligation kinds, IR variants or serialized host pointers. Core and
unaffected advanced extractions retain their current diagnostics and bytes.

```odin
call_proc :: proc(m: ^Module, name: string, state: ^Value, args: []Value, allocator := context.allocator) -> (ret: Value, f: Fault, ok: bool)
```

Keep call_proc_with and call_proc_borrows unchanged. The latter's external
pointee arguments retain their existing disjoint contract. The new aliasing
unit is a complete call rooted at a pointer-free signature, including optional
leading mutable state whose fields transitively contain no handles. No external
heap or implicit alias inference from equal Value contents. A helper specialized
into a root is covered there. Never present an independent disjoint-input
vector as evidence about aliases.

### Accepted source and limits

- Support bool, fixed-width integers and nonempty named records with scalar
  and pointer fields as T. Permit forward, self and mutual references through
  ^T. Keep ordinary finite-layout checks for by-value edges. Admit zeroed
  records, named and positional literals, local record copies and field updates.
- Support `p := new(T)`, `p: ^T`, typed nil, typed and inferred copies,
  `p = q`, `p = nil`, `p = new(T)`, pointer field assignment, == and !=
  with matching pointers or contextual nil on either side, explicit p^ and
  implicit selector dereference including chained reads and writes.
  Support these reads in declarations, assignments, returns, if conditions
  and simple arithmetic. Require a single well-defined operand order.
  Refuse effectful subexpressions, ambiguous multiple faulting operands and
  guarded reads under && or || unless checks stay inside the selected arm.
- Support free through heap aliases and deferred free of a bound local.
  Refuse deferred dereferences. Support same-package helpers taking ^T and scalar
  arguments, with scalar result or void. Handle argument equality, nil,
  local copies, stores, field updates and release in helpers. Allow straight
  line bodies, if arms and one terminal return. Calls occur as statements
  or the entire initializer, assignment RHS or return. Cap expansion at
  eight call sites per root, depth four. Refuse cycles and budget excess.
- Accept addresses of root-scope scalar or record locals in handle code.
  Use the actual local as storage. Keep existing scoped borrows for code
  using only the old address-of subset, including state fields and slices.
  No borrowing a handle or mixing exclusive writeback with handle access.
  Restrict addressable declarations and new sites in shared code to root
  procedure scope, executed once. Branches can select existing handles.
  Keep Phase 3 scoped owners, loops and containers on their existing path
  when no handles cross those scopes. Reject unsupported combinations.

## Invariants and lowering

1. Within one activation every addressable object has a unique nonzero ID.
   Use backing local index plus one, checked before conversion to u32.
   Represent ^T by a compiler-reserved ordinary Struct_Decl per nominal T
   with two u32 fields alloc_id and offset. Nil is exactly (0,0).
   Whole-object accesses have offset zero. Refuse interior pointers in
   this slice. Compare both fields without dereferencing and preserve nominal
   identity. Refuse non-nil comparison after a possible allocator address reuse.
   Prevent source construction, selection, casts and arithmetic on handles.
2. Each heap slot owns one zeroed T and an alive bit. Keep Phase 3's
   Mem_Owner and cleanup mask, with length and capacity one. Use a hidden
   backing local separate from every user handle. Stack targets are live
   for the root and never enter leak accounting. Cap the combined target
   table at eight. Never recycle IDs. Copying a record copies its handles
   shallowly. Rebinding changes only the destination handle. Overwriting
   the last reference to a live allocation leaves a leak at exit.
3. Resolve a pointer expression once into a hidden temporary. For the
   statically compatible targets emit ordinary guarded If_Stmt branches
   comparing IDs. Within the selected branch use the original Place for
   the cell or field. Reads assign a fresh typed result temporary, writes
   change that place immediately. Never update a detached record copy.
   For a chain, load each intermediate handle once and check the next hop.
   Direct local access and all aliases observe the same committed prefix.
4. Emit Memory_Check with original span before touching storage. Check
   Non_Null → Null_Deref, then valid target and offset → Index_OOB
   (Index_In_Bounds), then Live_Access → Use_After_Free for heap slots.
   Guard unmatched IDs explicitly even with zero candidates. free(nil)
   succeeds. Reject any free whose provenance may include stack storage.
   Conservatively refuse free of ^T if any T stack target exists in the root.
   For heap release check Live_Release → Double_Free and clear alive once.
   Emit one allocator obligation per logical release, e.g. select alive
   into a temporary before a single guarded check, then dispatch the clear.
   Retain Within_Capacity and Allocator_Succeeds for new. Extraction assumes
   allocator success. Native safety after a failed condition is unspecified.
5. Return snapshots the result before LIFO cleanup. Resolve deferred free
   against the bound local's exit value. Run No_Leak on backing slots
   after cleanup. First fault wins, including inside an expanded helper.
   Discard all staged changes and pending cleanup on fault. Evaluator gives
   ok=true and the fault, Quint preserves input state and names the fault,
   Lean gives Except.error. Success publishes only pointer-free outputs.
6. Forbid pointer or handle-containing returns, external state, ordinary
   value parameters, globals, captures, stores to caller-owned memory and
   addresses of helper or inner-block locals. Check transitively through
   records and arrays. Thus no stack ID can survive its frame. Reject
   unsupported paths even in dead branches and unused declarations.
   No new unchecked escape via generics, collections or linked packages.

## Acceptance and independent controls

Use separate fixtures under `tests/ir_pointers/` and external evaluator
tests in `ir/adv_tests/pointers_test.odin`. Fix literal answers before
extraction. Use state digit 6 initially and stage 42 in each fault case.

- Set A=3 and B=8. A helper writes 7 through its first argument and
  returns the second pointee. Select A or B for the second argument by
  boolean input. Expect 7 or 8, A=7 and B=8 in both cases. Test equality
  before and after selection, two different cells both initially 3,
  nil in both operand orders, nil to a guarded helper, and a stored handle
  passed alongside &x to a helper with both arguments pointing to x.
- Set x=4 and y=9. Link a.next=b, b.next=a, a.val=&x, b.val=&y.
  Copy a into a local record, write 12 through the copy's next.val,
  then read through b.val. Expect x=4, y=12, return 12 and the two-hop
  link equal to a (a and b are heap pointers, the copy is a^). Break links with nil and test default nil fields.
  Repeat with heap scalar targets and free each once. Test direct stack
  writes visible through aliases and helper changes visible on return.
- Check free through a copy, rebind original while retaining a live alias,
  deferred free after rebinding, nil free, lost last reference, dead
  read/write via another alias, helper release followed by caller read,
  double release through a field, nil explicit and implicit dereference,
  and stale next after node release. Assert exact fault, span, unchanged
  state and first-fault precedence over leak. Retain Phase 3 index tests.
- Require positioned refusals for rawptr, transmute, uintptr conversions,
  multi-pointers, same- and cross-allocation arithmetic, FFI, ^^T,
  mismatched pointees, interior addresses, escaping stack directly and
  via records, possible stack free, unbounded allocation, recursion and
  each stated limit plus one. Test boundary success and shadowed names.
  Use E_RAW_POINTER for unsupported representations, E_BORROW_ESCAPE
  for escape or unsafe provenance, E_HEAP_ALLOC for storage limits and
  E_UNSUPPORTED_SYNTAX for other unsupported forms. Distinguish native
  compiler errors from extractor diagnostics. Preserve core refusals.
- Compare both evaluator-generated vector suites by ID, input, return,
  every state field and exact fault against independent answers. Execute
  all Quint runs in one Rust batch and all Lean guards. Check the native
  driver against a source-derived safe allowlist before compiling it once.
  Execute actual Odin for every safe row. For faults run a separate checked
  Odin oracle using live flags and explicit nil checks, never native UB.
  Report both counts separately. Reject missing rows or empty coverage.
- Import fresh extraction in `pointer_spec.qnt`. Use Veil with one initial
  state and two steps choosing same, distinct, linked, dead or null, then
  idle. Record previous state, operation, result and tag. Verify exact
  alias and link effects, absence of unexpected faults and rollback.
  Require separate Veil counterexamples to neverSame, neverDead and
  neverNull with matching operation and outcome. Record explored bounds.
- In `PointerProofs.lean` prove alias_effect for both choices, linked_write,
  dead_alias, null_link and double_free over arbitrary initial state.
  Include caller preservation by applying the commit rule on error.
  Audit generated definitions and prove with raven-lean, warnings fatal,
  only propext, Classical.choice and Quot.sound allowed. Theorems cover
  extracted definitions. Translation, compiler and toolchain remain trusted.
- After a clean pass mutate isolated source copies once each. Change the
  same-case second argument to B (8 replaces 7), then independently redirect
  the linked store to a.val (x=12, y=9, return 9). Re-extract each, replay
  clean inputs natively and in the evaluator, require those divergences,
  Veil violations of aliasEffect or linkedWrite and exit 1 at the matching
  unchanged Lean theorem with a value mismatch. Reject unrelated errors,
  timeouts, surviving mutants or missing audit evidence.

## Implementation order
1. Add private `ir/ptr_types.odin` for pointee keys, handle layouts and
   target descriptors. Hook `frontend.odin:534-570,1227` to reserve stable
   capacity, register handles before records and validate pointees after
   resolution. Store scratch metadata on Ctx and Fn. Use module allocation
   for persistent fields, names and nodes. Check every allocation, growth
   and insertion. Keep IDs across growth, document borrows with
   `// lifetime:`, release scratch once and never defer writes to results.
2. In `ir/ptr_calls.odin` classify before signature lowering. Select shared
   pointer-free roots by typed pointer locals, new(record), pointer records,
   or copying, comparing, rebinding or forwarding a stored handle.
   Bare &local arguments alone (even repeated) keep legacy borrow checks.
   Resolve names lexically and refuse unsupported mixtures at the use site.
   Specialize direct callees receiving handles, transitively, even with nil.
   Keep their checked source signatures in load scratch. Expand each call
   into a fresh scope with saved actuals, fresh formal IDs, callee mode,
   isolated name lookup and a result temporary. Share only target metadata
   and storage. Treat a leading node pointer here as a handle. Require all
   uses of a specialized helper to be expanded, reject mixed callers.
   Account for each helper and call site in dump via expanded statements
   and original spans. Never emit a second copy-based body for these calls.
3. Add `ir/ptr_lower.odin` and `ir/ptr_access.odin`. Hook declaration,
   expression prelude, assignment, call, return and defer paths before
   legacy borrow/owner handling in lower.odin and defer_lower.odin.
   Factor slot initialization from mem_lower.odin. Mark has_memory so
   cleanup effects propagate. Use the existing staged evaluator, Quint
   fault sequencing and Lean Except path. Inspect dump and obligations
   for every hop. Test allocator refusal at each allocation and verify
   ok=false, no partial module, output or state publication.
4. Reclassify only the obsolete Phase 3 negatives listed above as positive
   advanced checks including Memory_Leak for lost ownership. Retain raw
   and escape controls. Update the two stage 13 expectations and replace
   the uninitialized r in `tests/adv_corpus/stage13/invalid/borrow_syntax.odin`
   with an unsupported multi-pointer at the same position. Preserve
   disjoint borrow mutants, golden files and core corpus.
5. Implement `tests/ir_pointers.py` following tests/ir_memory.py. Use mise
   Python 3.13, standard library argument arrays, unique .raven scratch,
   fixed seed 17, checked foreground children, complete logs and statuses.
   Run existing check-quint and check-lean before generation, check and
   inspect obligations on actual fixtures, then freshness on both outputs.
   Check before building, use -o:none and fail tests on bad memory.
   Batch small fixtures and enforce elapsed time under 120 seconds.
6. Add `"test:ir-pointers"` to `[tasks.test].depends` and insert exactly

```toml
[tasks."test:ir-pointers"]
description = "Compare shared pointer semantics in Odin, Raven IR, Quint and Lean"
depends = ["test:prepare"]
run = "python3 -B tests/ir_pointers.py"
```

7. The focused task runs differential vectors, audited Lean proofs and bounded Veil.
   The independent gate owns the remaining checks. Record results in workflow evidence.

## Gekko gaps

No platform primitives or duplicated application code surfaced in this IR slice.
Persistent external heaps, interior offsets, allocator failures, recursive
pointer traversal and concurrent mutation remain open.
