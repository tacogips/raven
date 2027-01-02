# Phase 3 · Scoped cleanup and owned memory in advanced Raven IR

Design for issue #1 at 817dcae3. Acceptance criteria below are prospective.

## Evidence and user journey

The earlier scan counted 151 defer diagnostics across 46 packages. It counted
other failures too, so this predicts no specific increase in accepted packages.
At this revision the following gaps remain.

- `ir/lower.odin:848-854,923-928,1384-1385,1454-1456,1509` rejects heap
  builtins, defer and local slice views. `ir/frontend.odin:1373,1405` already
  classifies state updates. `ir/types.odin:448-467,610-625` has structured
  statements and loop state, with no allocation lifetime or cleanup operation.
- `ir/eval.odin:25-53,1067-1096` has shared slice storage and transactional
  state, but no live allocation identity or lifetime fault. The arithmetic
  bridge already rolls back non-kernel faults (`ir/kernel_bridge.odin:140-154`).
- `ir/emit_quint.odin:659,908` and `ir/emit_lean_adv.odin:2350-2362` check
  physical indices only. `ir/checks.odin:217-233` lacks ownership obligations.
  `ir/vectors_native.odin:128-135,339-348` separates traps from model faults.
  Advanced vectors already compare fault names in `ir/vectors_quint.odin:315-319`
  and `ir/vectors_lean.odin:124-126`.
- Preserve the core negative fixtures in `tests/ir_corpus/invalid/effects_alloc.odin`
  and `effects_defer_using_context.odin`, and the byte comparisons in
  `tests/backend_gate.py:5-15`. The native comparison in `tests/adv_stage14.py:3-10`
  alone does not execute the two extracted models.

After `mise run build:cli`, run `bin/raven-ir check --fragment=advanced PKG`
with native checking enabled. Inspect `obligations` and `dump` with the same
arguments. Fix an unsupported operation at its source span. Extract with
`extract-quint` and `extract-lean` using the same fragment, module name and
bounds as their freshness and vector commands. A successful check establishes
representability. Discharge the listed conditions before claiming memory safety.

## Public contract and boundaries

Keep the production changes in package `ir`. Keep `ir/cmd` as consumer
(`ir/cmd/main.odin:91-96,129,155`), retain the import of `ir/kernel` for
arithmetic and commit, and add no IO, platform or solver dependencies to either.
No new flags, caller heap, package, language, checker or exported procedures.
Preserve `call_proc(m: ^Module, name: string, state: ^Value, args: []Value,
allocator := context.allocator) -> (ret: Value, f: Fault, ok: bool)`,
`call_proc_with`, `call_proc_borrows`, extraction and vector signatures.

Append `Null_Deref`, `Use_After_Free`, `Double_Free`, `Capacity_Exceeded` and
`Memory_Leak` to `Fault_Kind`. Reuse `Index_OOB`. Append `Allocator_Succeeds`,
`Within_Capacity`, `Non_Null`, `Live_Access`, `Live_Release`, `No_Leak` to
`Obligation_Kind`. Reuse `Index_In_Bounds`. Add one `Stmt_Node` variant
`Memory_Check :: struct { condition: ^Expr, fault: Fault_Kind, obligation: Obligation_Kind, owner: int }`.
The condition must hold, owner is the allocation local ID, span is on Stmt.
Use `E_HEAP_ALLOC` with a specific reason for unsupported owner forms,
`E_BORROW_ESCAPE` for escapes and `E_DEFER` for unsupported cleanup.
Unrelated diagnostics and core behavior stay unchanged.

### Accepted source

- Advanced ordinary procedures and leading `^State` updates, including calls
  between them. Accept `p := new(T)`, `p: ^T = nil`, `a := make([]T, n)`,
  `d := make([dynamic]T, n)` with builtin fixed-width integer or bool T.
  Accept nonnegative literals and u8/u16/u32 sizes, fixed-width integer indices.
  Resolve names and types before recognizing builtins. Respect local shadowing.
- Support `p^`, `a[i]`, `d[i]` as entire local initializer, assignment RHS
  or return value, and as simple assignment targets with scalar RHS.
  Support `u32(len(a))`, `u32(len(d))`, `u32(cap(d))`, `free(p)`,
  `delete(a)`, `delete(d)`, `resize(&d, n)`. Permit a direct owner read on
  the RHS of a write. Require side-effect-free, total index, size and other
  operands when order would be ambiguous. Reject nested reads in short-circuit
  expressions until checks can remain conditional.
- The pinned runtime's `base/runtime/core_builtin.odin:490-499,609-613,635-665,1679-1727`
  releases slices by length and dynamic arrays by capacity. Resize operates on
  a dynamic array pointer. Do not invent a slice resize overload. Recognize
  only this narrow dynamic owner path before the generic type rejection.
- Admit `defer` of a simple assignment, void state update, release, resize, or
  a brace block of these in source order. Reject jumps, declaration, nested
  defer and unsupported effects inside cleanup. Reject combining scoped
  address borrows with cleanup in the same procedure until writeback order
  is verified. Reject mutable slice parameters in procedures using or calling
  these effects transitively. The slice journal restores only host refusal
  (`ir/eval.odin:311-318`). Keep unrelated advanced code unchanged.

## Invariants and transition rules

**Representation.** Use private `Mem_Owner` descriptors in the lowering frame.
Each declaration creates a unique logical slot keyed by activation, lexical
scope instance and local ID. ID zero denotes nil, use local index plus one
for a non-nil site. Offset is zero for a root and the checked element index
for an access. No interior handle survives a statement. Each slot comprises
hidden ordinary IR locals for alive (bool), length and capacity (u32), and
a zeroed fixed array of T. Use one cell for new and eight for containers.
Limit owner declarations to eight per procedure, diagnose excess statically.
The ninth element requested dynamically faults. These are verification
bounds, never saturation or a claim that the native allocator has this limit.

**Invariant.** Every active non-null handle has exactly one slot and one
owner. A live slot satisfies 0 ≤ length ≤ capacity ≤ cell bound. Its visible
prefix equals native elements. Dead slots retain identity until scope exit.
No owner copy, rebinding, parameter, return, field, capture, reslice, cast,
pointer arithmetic, custom allocator, FFI, raw pointer or unrecognized use.
Resolve owner references by scoped ID before ordinary local or borrow lowering.
Ensure no fallback can expose a synthetic local as an ordinary value.
A new iteration can reuse storage only after the previous scope has ended.
A callee has a disjoint frame and cannot change caller slots. This makes
the abstract heap a product of frames threaded with the existing local
environment and working State through branches, calls and loop carries.
There is no global table or need to serialize handles at procedure boundaries.

**Operations.** Evaluate operands once into hidden temporaries. Check sizes
before conversion and indexing. Allocation starts with length = capacity = n
(one for new), all cells zero. At zero size track an empty owner with no
backing allocation, allow delete and resize, and require no release for cap 0.
Nil dereference faults, free(nil) is inert. For non-nil owners check alive
before logical bounds, then use the ordinary physical array operation.
A dead read, write or resize faults Use_After_Free. Release marks dead once,
a second release faults Double_Free. Treat repeated release of a zero-capacity
empty buffer as inert. A nil or empty slice index is Index_OOB.
Resize first checks alive and the bound, preserves the common prefix, sets
capacity to max(old capacity, n) and zeroes newly visible cells including
regrowth after shrink. Emit eight guarded assignments, with no unbounded loop.
Length and capacity queries on a released descriptor read retained metadata,
never storage. Require release of a shrunk-to-zero slot with positive capacity.

**Soundness boundary.** For every allocation, growth requiring storage and
release, report an independent Allocator_Succeeds obligation at the operation
span (derive alongside Within_Capacity or Live_Release, including a
constant true capacity check for new).
Default allocator error or ignored optional error is an open failure branch
covered by that obligation. Success-path extraction is conditional on it.
Never infer allocator success from the eight-cell bound or label a proof
unconditional. Include this assumption in generated memory module comments
and test the obligation inventory. Reject explicit error handling outside
the subset. Capacity_Exceeded and Memory_Leak denote failed verification
conditions even if the native operation would proceed. Beyond a failed
condition there is no native result claim. Host allocation refusal instead
returns ok=false or rejects extraction, never a modeled fault or partial file.

**Cleanup.** Lower each deferred body at registration to bind lexical IDs,
evaluate its operands at exit. Maintain a stack of cleanup lists aligned to
procedure, block, if arm, switch case and iteration. Only reached declarations
register. On normal exit emit that scope's list in reverse then check each
owner in declaration order for dead or zero capacity. On return evaluate
and copy the result once before cleanup, including a stateful call result,
then unwind through the procedure and return the saved value. On break or
continue unwind through the target loop body only, before any continue post.
Never pop compiler frames while emitting an alternate exit. Emit independent
statement copies where later passes mutate nodes. No second cleanup on a
terminated path. Diagnose unsupported labels. Run borrow and loop analysis
on expanded statements so deferred writes enter loop state.

**Failure.** First failing operation wins with its original span, including
a return expression, cleanup or leak check. A fault aborts remaining work,
including pending defers. Odin traps do not supply a normal unwinding exit.
Verification failures use Raven rollback, with no assertion that native
unsafe code recovers. Discard the whole working frame and staged state,
propagate the first fault through calls, publish no outputs. Quint returns
the input state and fault name, Lean returns Except.error and the caller
retains its input. Successful return implies every positive-capacity owner
was released exactly once. No leak check may obscure an earlier fault.

## Implementation order

1. Add `ir/mem_types.odin` and `ir/defer_lower.odin`. Hook frame storage in
   frontend/Fn, scope entry and exit at `ir/lower.odin:251-286,1212-1238`,
   branches and returns at 1352, 1384, 1390 and 1765 onward. Reuse the
   hidden return temporary pattern at 1793-1810. Cover single-statement arms.
2. Add `ir/mem_lower.odin` for scoped owner resolution, guarded operations
   and exit obligations. Use ordinary Local_Decl, Assign, If_Stmt and Place.
   Register Memory_Check in types, visit its predicate in checks, JSON dump,
   borrow, loop, generic and backend walkers. Mark memory modules advanced
   in backend_gate even for nil-only cases. Preserve old core output bytes.
3. Add `ir/mem_eval.odin`, `ir/mem_quint.odin`, `ir/mem_lean.odin` with small
   dispatch hooks in eval, emit_quint and emit_lean_adv. Evaluate predicate
   faults first, use Quint fseq/fcond and safe fallback indices, Lean throw
   and existing checked vector operations. Keep new Lean constructors out
   of unchanged extractions if freshness requires it. Inspect exhaustive
   switches and fault enumeration tests. Do not change kernel ordinals.
4. Use the module allocator for IR and existing extraction gates for text.
   Check handles, reserve and append errors before publication. Keep IDs
   across growth, document each pointer owner with `// lifetime:`. Release
   scratch on every path, never assign or free named results in defer.
   Exercise host allocation refusal with the existing allocation harness.
5. Reuse both vector generators and native sink. In `ir/mem_vectors.odin`
   classify lifetime, null, leak and capacity failures as model-only.
   Run safe calls against compiled source and isolated bounds traps only
   on known live buffers. Never rely on undefined native behavior for a
   fault oracle. Keep unsafe fixtures out of native batch execution even
   if a broken evaluator predicts success.
6. Add `tests/ir_memory.py`, fixtures and independent contracts under
   `tests/ir_memory/`, and an external evaluator test in `ir/adv_tests/`.
   Use Python 3.13 standard library argument arrays, private .raven scratch,
   fixed seeds, one small combined extraction per baseline, bounded subprocess
   timeouts and one debug build per executed package. Check before building.
   Check existing freshness before regeneration, then check both new outputs.
7. Add `"test:ir-memory"` to `[tasks.test].depends` and this exact mise block.

```toml
[tasks."test:ir-memory"]
description = "Compare scoped defer and owned memory in Odin, Raven IR, Quint and Lean"
depends = ["test:prepare"]
run = "python3 -B tests/ir_memory.py"
```

## Acceptance and controls

- From state digit 0, register append 1 then 2, enter a block deferring 3.
  Block exit yields 3, early return saves 3 and commits 321. Also expect
  321 on fallthrough. Change a deferred operand from 4 to 7 and expect 7.
  Return before registration skips it. Loop continue then break appends 12
  for iterations 1 and 2, then outer cleanup appends 9 to give 129.
- Two new cells start at zero, writing 7 to one leaves the other zero.
  Return 7 before deferred free. Make length 2, write [5,9], shrink to 1,
  grow to 3 and expect [5,0,0], cap 3. Check slice write/read and delete,
  size 0, 8 and 9, index -1 and length, nil, dead read/write/resize,
  double free/delete including deferred release, and leak on both exits.
  Stage state 42 from 6 before each failed call and require 6 afterward.
  A failed return division precedes deferred double free. Check exact tags,
  spans, obligation kinds, nested calls, branch isolation and refusal cases.
- Run both vector suites with native output and independent literal answers.
  Compare every successful field, return and vector ID. For model faults
  run a separate checked Odin oracle using explicit live flags and lengths
  on the same inputs, compare exact tags and unchanged state. Never count a
  skipped model row as native execution. Verify refusal of each excluded
  class and unchanged core diagnostics. Fail on empty coverage.
- Independently import extraction in Quint. Use Veil over one initial state,
  two steps choosing safe release, leak, dead access or repeated release,
  with idle and previous state, operation and fault recorded. Require exact
  outcomes and rollback, refute unreachable-success and unreachable-fault
  witnesses. In Lean prove named cleanup_order, released_ok, dead_read,
  double_release and leak_exit over arbitrary initial state for these
  fixtures, including caller preservation on error. Audit axioms. These
  check extracted procedures within the allocator assumptions, not compiler
  correctness. Record bounds, verdicts, full logs, statuses and elapsed time.
- After clean passes swap the two deferred digits in copied Odin, then
  independently omit a deferred free. Re-extract each. Require 312 vs 321
  and Memory_Leak vs success respectively, unchanged Quint properties and
  named Lean proofs to fail for those reasons. Compare the first with real
  native output and detect the second with a native tracking allocator.
  Reject compile errors, crashes, timeouts and surviving mutants as evidence.
  Batch contracts and vectors to keep the measured task under 120 seconds.
  Run the existing gates and full suite separately after implementation.

## Gekko gaps

No graphics, input, platform primitives or shared application code are involved.
General aliases, escaping owners, allocator implementations and concurrency remain open.
