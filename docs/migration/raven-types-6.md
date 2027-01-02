# Bounded schedules in advanced Raven IR

## Contract and current gap
For a validated pair of straight-line workers, every enabled next instruction has
exactly one successor. The union of those choices includes every sequentially
consistent (SC) schedule of the declared steps. A plain increment takes separate
read and write steps. A lock, unlock or SC operation has one linearization point.
The contract covers scheduled Odin procedures. It excludes arbitrary native threads and undefined races.

Source and test evidence at efbfae22

* Phase 5 already resolves relative packages. See ir/pkg_imports.odin:353-379,394-416.
  It special-cases the annotation import and refuses collection paths such as
  core:thread. ir/frontend.odin:608,778-820,873 rejects foreign declarations,
  unknown attributes and raw pointers. cli/ir.odin:311-330 runs the compiler first.
* ir/types.odin:663-689,753-772 records procedures and a module without worker
  membership, PCs or ownership. ir/frontend.odin:524-586 lowers bodies and checks
  borrows and loops. ir/eval.odin:1055-1066 commits one successful call with
  no scheduler. ir/checks.odin:216-232 lists arithmetic and bounds obligations.
* ir/backend_gate.odin:49-62 uses features to select advanced output. Scalar
  steps could otherwise take the core path. ir/emit_quint.odin:1752-1756,2072-2086
  emits transactional functions, without interleavings. ir/emit_lean.odin:1195-1204
  selects advanced Except functions. ir/emit_lean_adv.odin:2190-2226 closes their namespace.
* tests/ir_imports.py:36-65,204-265 checks extraction, native results and freshness.
  tests/stage9_examples.py:364-390 separates checking from reachability.
  Neither supplies a scheduled worker oracle. tests/_port_base_common.py:73-86
  gives the Veil verdict format. No thread or atomic primitive lowering found in ir/.

## Authoring and use
Opt in with a new valueless procedure attribute `@(raven_thread)` in advanced
mode. Add raven_thread only to the advanced source check's custom attributes
(cli/ir.odin:324, parsed.advanced). Leave core and unmarked packages unchanged.
Compile the native fixture with `-custom-attribute:raven_checked,raven_wrap,raven_thread`.

Use one root package with exactly this State layout and only marked procedures.
Group fields or declare them separately in this order. All initial values are zero.

```odin
State :: struct { x, a, l0, l1, m0, m1: u8, ok0, ok1: bool }
@(raven_thread)
t0_0_lock0 :: proc(s: ^State) { s.m0 = 1 }
@(raven_thread)
t0_1_read :: proc(s: ^State) { s.l0 = s.x }
@(raven_thread, raven_wrap)
t0_2_write_add :: proc(s: ^State) { s.x = s.l0 + 1 }
@(raven_thread)
t0_3_unlock0 :: proc(s: ^State) { s.m0 = 0 }
```

Add worker 1 by changing t0 to t1, l0 to l1 and owner 1 to 2.
Run `mise run build:cli`, then `raven-ir check --fragment=advanced app`.
Use the same fragment and path for dump, obligations, extract-quint and extract-lean.
Extract with `--module workers -o workers.qnt` and `--module Workers -o Workers.lean`
respectively. Use check-quint and check-lean with the same module options and
the output as second operand before replacing an existing extraction and after generation.
Import workers.* from "./workers" in a separate workers_spec module. Run
`raven quint verify workers_spec.qnt --main workers_spec --invariant safe`.
Use the recorded thread and pre-PC to reproduce a failure. Import Workers in
a separate proof and run `raven-lean prove WorkersProofs.lean` in its prepared project.

## Closed step contract
Names are `tI_P_OP`, I in {0,1}, P canonical decimal 0 through 7.
Each worker has 1 through 8 unique contiguous PCs starting at 0. Order by PC
regardless of file order. Procedures have exactly one leading ^State and no
other inputs, locals or results. Validate actual resolved types, roots, fields,
statement count, operators, literals and branch structure against this table.
Here L and B denote lI and okI, M denotes mK for K in {0,1}, T is I+1,
and N, E, D are independent u8 literals. Each row is the complete body effect.

| OP | Required Odin body, omitting s. |
|---|---|
| lockK | M = T |
| unlockK | M = 0 |
| read | L = x |
| write_add | x = L + N |
| atomic_load | L = a |
| atomic_store | a = N |
| atomic_add | L = a followed by a = a + N |
| atomic_compare_exchange | L = a followed by B = L == E followed by if B { a = D } |
| idle | empty body, consumes one PC |

Both additions require wrap mode, modulo 256. CAS is strong, returns the old
value and success, and preserves a on failure. All atomic operations use the
same SC order as the schedule. Only a is atomic. No memory order argument.
Only the current worker writes its locals. No implicit merging of plain accesses.
A procedure is a primitive with a scheduler precondition. Direct calls bypass
that precondition. The native driver must check it before calling.

Reject a partial marker set, duplicate or valued markers, generics, imports,
extra declarations, calls, aliases, extra effects, changed comparisons, wrong
owners, invalid PCs and unknown operations. Check before transformations that
could erase unsupported syntax and cross-check typed bodies after lowering.
Do not relax existing file selection, import, pointer or foreign checks.
Walk each worker with two initially clear held bits. Reject repeated acquisition,
release without that worker's acquisition and exit holding either lock. This
is exact for successful prefixes of straight-line code. Keep inverted orders
legal so the checker can reach deadlock. Report a source span and specific reason
using E_UNSUPPORTED_SYNTAX for new shape errors, retaining earlier diagnostics.
Reject the entire module, including errors in unused code. Never fall back to
ordinary extraction after seeing an invalid marker.

## Representation and transition API
Keep ir as owner per ODIN-PACKAGES.md. Add no imports into ir/kernel, formal
or the replay runtime. Keep CLI process handling separate. Add these public
declarations in ir/concurrency_types.odin and a zero-valued Module.schedule
of type Schedule in ir/types.odin. Keep helper procedures package-private.

```odin
Schedule :: struct { present: bool, count: [2]u8, steps: [2][8]Thread_Step }
Thread_Step :: struct { proc_index: int, op: Thread_Op, mutex: u8 }
Thread_Op :: enum u8 { Invalid, Lock, Unlock, Read, Write_Add, Atomic_Load,
    Atomic_Store, Atomic_Add, Atomic_Compare_Exchange, Idle }
Run_State :: struct {
    x, a, l0, l1, m0, m1: u8,
    ok0, ok1: bool,
    pc: [2]u8,
    seen01, seen10: bool,
}
Step_Status :: enum u8 { Invalid, Advanced, Blocked, Done, Double_Lock, Unowned }
schedule_step :: proc(m: ^Module, before: Run_State, tid, pc: u8,
                      scratch: mem.Allocator) -> (Run_State, Step_Status, bool)
schedule_flags :: proc(m: ^Module, s: Run_State) ->
    (complete, deadlock, race, inversion, valid: bool)
```

The schedule indexes existing Proc_Decl bodies, spans and literals. Keep no
second expression language. In dump add only for marked modules a schedule
array in thread then PC order with tid, pc, proc name, op and mutex (0 for
non-lock ops). Keep existing body obligations. Add Mutex_Free and Mutex_Owned
obligations for corresponding guards with procedure span and u8 type.
No dynamic bound gaps. Existing procedure vectors cover individual bodies only.

* Require a valid marked module, owner codes 0..2 and PCs no greater than
  counts. Check tid before indexing, require supplied pc equal to that worker's
  PC. Bad inputs give Invalid and unchanged state. Structurally invalid states
  yield all flags false. Invalid requests are semantic results with true
  transport success. Failed module load or allocation returns unchanged state,
  Invalid and false. Never use a partial result.
* At count return Done. Lock on another owner returns Blocked, on self
  Double_Lock. Unlock by anyone except the owner returns Unowned. None
  advances. Test defensive errors with injected owner states. For every other
  case call the indexed body via call_proc on a private State value. On success
  copy all fields, increment just pc[tid], return Advanced. Unexpected body
  faults fail closed. Check range before narrowing. Never index the terminal PC.
* On successful nested lock set seen01 for holding m0 while acquiring m1,
  seen10 for the reverse. Bits persist. Inversion means both orders occurred
  on this trace. This can happen without deadlock. Complete means both done.
  Deadlock means unfinished with all unfinished workers blocked by another
  owner. Misuse is an error, never a blocked transition.
* Race means both next operations access x and at least one writes, with
  both enabled. This detects an immediately schedulable conflicting pair.
  Check at every reachable state, including init. Distinct from lost updates,
  and from a general happens-before analysis. Continue through conflicts to
  expose wrong final values. No scheduler choices after completion or deadlock.
* Schedule and runtime records own no heap data. Module arena owns procedures
  until destroy_module. Store indices only after finalization. Caller supplies
  a per-step scratch arena for Value fields and call_proc results and resets it
  after copying scalars. Check every allocation and handle, propagate refusal
  through existing extraction gates and publish once. Name pointer owners with
  // lifetime: comments. Never free or assign named results in defer. No host
  threads, synchronization handles or unsafe memory needed.

## Generated semantics and independent evidence
Force probe_advanced for marked modules. Append definitions inside each
existing hashed body using emitter name maps and collision checks.
Quint RunState has st: State, pc0, pc1, seen01, seen10. Export pure
initial, advance(r,t,p) returning {next, status} with enum spellings as
strings, and complete(r), deadlock(r), race(r), inversion(r). Dispatch to
existing emitted functions, treating nonempty fault as explicit failure.
Emit variables current, tid, pc, op and faulted. init sets initial, -1, -1,
"init", false. step chooses any of two guarded worker actions, each reading
its own PC, recording "step" and pre-inputs and assigning all variables.
Fault on any unexpected non-Advanced result. Only when complete, deadlocked
or faulted use "idle" with -1 inputs preserving state and fault. Separate
this from a source idle instruction. D1–D3 follow from choosing a worker
first, testing readiness before work and deriving all inputs without products
or retries. At most 16 advances then one idle for simulation. Veil runs to
exhaustion without a depth cutoff. Every advance increases the PC sum by one.

Lean exports RunState with the same fields, initial, StepStatus, advance
(RunState → Nat → Nat → Except RavenFault (RunState × StepStatus)) and the
four Bool predicates. Use existing UInt8 State and Nat PCs. Propagate body
errors, with no committed successor. Prove independent frame and result
equations for lock success, contention, bad release, wrapped fetch-add and both
CAS outcomes over arbitrary payloads under stated PC and owner assumptions.
Prove invalid selection preserves state. Check explicit .ok cases and error
propagation at the wrapper boundary. No reachable arithmetic fault required.
Audit axioms, forbid admits. Theorems cover emitted definitions. Compiler,
translation and checking tools remain trusted.

## Acceptance and controls
1. Check the counter above with Veil. Independent safe requires no fault, race,
   inversion or deadlock, owner I+1 iff worker I's PC is 1..3, and x equal to
   the number of PCs at least 3. Require exit 0 and a positive Veil state count.
   Witness either worker first and completion at x=2. Check terminal idle.
2. Remove worker 0's lock and unlock by replacing both with marked idle steps.
   Re-extract. Require Veil rejection of race freedom and separately of
   complete implies x=2. Schedule 0,1,0,1,0,1,0,1 reads zero twice then writes
   one twice. Require a real trace, replay each input and verify the bad state.
3. Both workers lock0, lock1, unlock1, unlock0. Verify progress and order.
   Mutate worker 1 to lock1, lock0, unlock0, unlock1. After 0,1 owners are
   (1,2), PCs (1,1), neither can progress. Require Veil rejection of noDeadlock.
   Serial execution instead sets both order bits. Require rejection of noInversion.
4. Worker 0 stores 255, adds 2, loads. Worker 1 performs CAS(1,7).
   Schedule 0,0,1,0 yields old 255 then old 1, true, final a=l0=7.
   Schedule 0,1,0,0 yields old 255 and false for CAS, final a=l0=1.
   Compare every field after each prefix including stale PC, bad id and blocked cases.
5. For both source mutants require clean baseline first, stale checks fail,
   fresh checks pass, exit 1 naming the violated invariant and veil, Rust ITF
   witness, mutant native divergence on clean traces and failure of unchanged named
   Lean theorem firstOwner or secondOrder at its proof line. Reject unrelated
   failures, missing evidence, timeouts and inconclusive verdicts. Use explicit
   schedules and independent expected rows across compiled fixture, evaluator,
   Quint and Lean. Native dispatch uses fixture procedures and independent
   guard logic. Never copy expected output into actuals or enumerate a graph in Python.
6. Refuse all malformed shapes above, PC 8, missing PC, third worker, relaxed
   order, weak CAS, dynamic spawn, core:thread, OS foreign call, rawptr, double
   lock and unowned unlock. Assert worker diagnostic and span, compiler gate
   separately, no output on error. Check core rejection, unchanged ordinary
   snapshots and allocation refusal at every new allocation.

## Delivery sequence
1. Add tests/ir_concurrency.py and tests/ir_concurrency/ fixtures, external
   Odin driver, independent specs and proofs. Capture baseline marker refusal.
2. Add types, CLI attribute, frontend marker and final validation hook,
   ir/concurrency_lower.odin, dump and obligation hooks in json.odin and checks.odin.
3. Implement ir/concurrency_eval.odin and compare fixed native prefixes.
4. Hook backend_gate.odin, emit_quint.odin and emit_lean_adv.odin to new
   ir/concurrency_quint.odin and ir/concurrency_lean.odin. Run freshness,
   independent verification, replay and proofs, then both controls.
5. Add "test:ir-concurrency" to mise.toml [tasks.test] depends and insert exactly

```toml
[tasks."test:ir-concurrency"]
description = "Check bounded SC schedules across Odin, Raven IR, Quint, Veil and Lean"
depends = ["test:prepare"]
run = "python -B tests/ir_concurrency.py"
```

6. Use Python 3.13 standard library, foreground argument arrays, isolated .raven
   output, complete logs with exits and elapsed times. Check before builds,
   build once per executed source with -o:none. Batch prefix checks, reuse
   prepared tools, enforce under 120 seconds and run mise run test after implementation.
   Record measured coverage and gaps. No changes to generated files or pins.

## Gekko gaps and open scope
Dynamic workers, weak memory, actual OS bindings, arbitrary pointers, fairness,
loops and general race analysis remain outside this contract. No rendering or
platform primitives needed. No cross-application duplication observed in scope.
