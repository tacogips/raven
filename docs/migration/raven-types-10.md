# Phase 10 · Advanced library boundaries

## Baseline and decision

At c2487ce4de67 the phase 7 graph already links pure workspace dependencies.
* `ir/pkg_imports.odin:227-258,261-322,454-545` selects one workspace, interns
  directories by path and identity, special-cases raven:spec and rejects vendor
  and collection components. Every new target goes through read_package.
  `tests/ir_imports.py:294-303,318-329` covers refusals including impure imports.
* `ir/pkg_scope.odin:104-166` handles shadowing, inaccessible members and dependency
  effects. `ir/frontend.odin:594-679` resolves signatures before bodies and checks
  effects again after mutation analysis. Preserve these passes for source imports.
* `cli/ir.odin:241-247,315-339` checks Odin first. Environment flags can teach
  Odin a collection, but `ir/args/args.odin:8-16,45-71` passes no such policy to IR.
* `ir/lower.odin:1192-1264` binds typed arguments to one concrete callee.
  `ir/types.odin:674-696` stores parameters as a local prefix. There is no
  external choice input. `ir/checks.odin:222-246` and `ir/cmd/main.odin:92-96`
  report operation obligations without a library trust record.
* Reuse faulting guards (`ir/eval.odin:443-452`, `ir/emit_quint.odin:643-644`,
  `ir/emit_lean_adv.odin:637-640`), cleanup (`ir/defer_lower.odin:13-67`) and
  exit leak checks (`ir/mem_lower.odin:240`). The memory suite already checks
  rollback, release and source mutants (`tests/ir_memory.py:394-435`).

Invariant for review before implementation — every accepted concrete caller execution
whose library satisfies the recorded assumptions has a corresponding IR execution.
At each reached call, evaluate operands once, in order. Check requires before producing
a result. Each dynamic choice is independent. Ordinary library failure continues through
caller code. A verification fault aborts and publishes no state. Refuse any case where
the translation cannot preserve this relation. No new IR or checker is needed.

## User journey and public surface

Choose explicit CLI policy for this slice. From the workspace run
`raven ir check --fragment=advanced --allow-odin mathlib=deps/math --contract-root ioext=deps/io --contracts api.json app`.
Use identical flags with obligations, dump, bounds, extract-quint, extract-lean and
check-quint/check-lean. Inspect assumptions, then supply every outcome in an independent
Quint harness and quantify over the same parameters in a separate Lean proof.
The compiler still needs a matching Odin interface, possibly an FFI wrapper.
Only the verifier substitutes a contract. Native checking alone cannot establish it.

* Append `allow_odin, contract_roots: [dynamic]string` and `contracts: string` to
  args.Options. Append the same fields with slices `[]string` and string to ir.Options.
  Keep load_path, call_proc[_with] and extraction signatures. Strings borrow argv.
  Repeat each root option as NAME=DIR, split once, resolve from cwd. One FILE from cwd.
  Root names are ASCII identifiers excluding _, core, base, shared and raven. Reserve
  vendor for the compiler's actual vendor directory. Reject duplicate names across
  modes, missing/empty/option-like operands, contracts without roots or vice versa,
  core and --all combinations as usage errors. Only advanced directory loads accept
  policy, including via the Odin API. Defaults and existing generated text stay identical.
* For each ordinary mapping add exactly one `-collection:NAME=DIR` argv element to
  native check. Reject competing environment collection overrides for those names.
  For vendor require DIR identical to the active `odin root` vendor directory, no
  rebinding. Validate in the launcher, use ODIN_ROOT/vendor in the matching worker
  and refuse a mismatch. A named mapping may point at a project vendor subtree.
  No policy comes from environment flags. Keep native diagnostics first. Test worker
  refusals with the existing compiler bypass when Odin cannot resolve the import.
* --allow-odin authorizes source under that collection only. --contract-root grants
  no source access. A contract targets one exact NAME:sub/path. Import aliases and
  default package names work. Relative vendor traversal remains forbidden.
  Refuse --native vectors for contract graphs before writing anything. Model-only
  vectors use the expanded signatures and are samples. Keep source-only vectors
  working with the same native mappings, including qualified dependency types.

### Version 1 manifest

```json
{
  "version": 1,
  "packages": [{
    "path": "ioext:reader", "name": "reader",
    "types": [{"name":"Result","fields":[["value","u8"],["ok","bool"]]}],
    "procs": [
      {"name":"fetch","params":[["x","u8"]],"returns":"Result",
       "requires":[["x","!=",0]],"outcome":"try_identity","reads":[],"writes":[]},
      {"name":"echo","params":[["x","u8"]],"returns":"u8",
       "outcome":"identity","reads":[],"writes":[]},
      {"name":"ready","params":[],"returns":"bool",
       "outcome":"any_bool","reads":[],"writes":[]}
    ]
  }],
  "choices": {"apply":1}
}
```

All keys required except requires (default []). Reject unknown or duplicate JSON keys,
wrong kinds, trailing data, duplicate packages, names or parameters, unknown references,
invalid identifiers, keywords, reserved generated names, and inconsistent shapes with
E_CONTRACT and field path. Validate even unused declarations. Limit file to 64 KiB,
nesting to 16 and choice counts to 1..16 per public entry, absent means zero.
Accept a nonempty package list, nonempty procs and zero or more named value structs
of exactly the shown ordered layout. No code strings. These three signatures are
templates with user names. identity also accepts bool→bool. Requires is a conjunction
of [parameter, "==" or "!=", same-typed literal] with exact bool or integer 0..255.
Empty reads/writes bound access to external or caller state to zero. Value arguments
are copies. Assume termination, no traps, callbacks, retention or observable side
effects under requires. Reject nonempty effects. Model state changes in the caller.

identity returns its input. any_bool returns either Boolean. try_identity returns
(value=x, ok=true) or (value=0, ok=false), including when x=0 if allowed.
This is a deterministic success value with a fresh success bit. Failure is valid data.
The caller's choices object declares the exact number of syntactic choice calls
per entry so signatures are complete before lowering. A missing, unused or excess
slot is an error. Include the slot-to-span mapping in obligations.

## Package boundaries, ownership and implementation order

1. Add the task below and start with failing fixtures under tests/ir_contracts/.
   Wire the parser, help and option transfer in ir/args/args.odin, cli/ir.odin
   and ir/cmd/main.odin. Keep runner IO in cli, all policy and model logic in
   private ir/contract_*.odin helpers. No cli import in ir, no changes to ir/kernel,
   stdlib or oracle files. Depend only on existing IR and Odin core facilities.
2. In ir/contract_manifest.odin parse strict JSON with duplicate detection before
   map conversion. Validate root and manifest inputs again at load_path/load_inputs
   in ir/frontend.odin. Use the stable regular-file open/read/close checks from
   ir/pkg_imports.odin:375-417. Reject links in path components, inaccessible or
   changing files, size errors and short reads. Assume a stable tree during a run.
3. In ir/contract_imports.odin extend Package_Graph and Package_Node with root
   policy and per-node boundary. Hook bind_package_import before relative resolution
   and visit_package before read_package. Require ordinary quoted collection paths,
   one colon and nonempty safe components. Reject dots, escapes, backslashes,
   nested vendor, links, aliases and case tricks. Check each segment with lstat,
   containment and canonical spelling. Permit an explicit vendor component only
   in the configured root. Reject overlapping mapped roots and entry inside one.
   For relative edges keep the originating boundary and forbid crossing into any
   mapped tree even via intermediate components. Continue checking identity, depth,
   cycles, build tags, privacy and transitive imports. E_IMPORT for policy violations.
   Use logical NAME:path labels, including for relative children. Adapt pkg_native.odin
   to preserve these labels. Source edges always run normal read_package and lowering.
4. For an exact contracted directory, validate its identity but never enumerate
   or parse its implementation. In ir/contract_stubs.odin render validated templates
   into one in-memory Odin Source_File per package. Use parse_one and append_package_file
   with normal visibility, then normal graph ordering and lookup. Only declared
   structs and procedures exist. Never fall through on unknown symbols or packages.
   Record stub identity by node and entry, never by matching a source name.
   Hash the raw manifest as a fixed logical file via hash_source as well as stub
   and selected source bytes. Both freshness checks must detect policy text drift.
5. In ir/contract_lower.odin append private bool value parameters RvnChoice0, …
   after user inputs via add_param before frontend.odin:1852 on listed entry
   signatures and one on each choice stub. Reserve the prefix against user source,
   hide slots from caller lexical lookup and reject internal calls to expanded
   entries even if extra arguments supplied. Stub templates return the slot or
   branch on it. For contracted calls in lower_pure_call check exact positional
   source arity, lower_args against a borrowed signature view trimmed to visible
   parameters, then append a typed local reference to the next slot and record
   the ordinary Call. No source can provide a stub slot. Reject alternate binding
   paths. Record order by lowering completed calls, inner before outer.
6. Limit choice calls to direct calls in ordinary public entry bodies, outside
   loops, recursion, deferred bodies, generics, inlined helpers and concurrency.
   Reject repeated evaluation contexts including loop conditions and specifications.
   Validate counts and inbound edges after lowering using the call graph and IR
   walk. Refuse duplicated choice uses after rewriting. Deterministic calls need
   no slot. Branches may skip slots. Independent universal bits cover every
   feasible history even with early returns or short circuiting.
7. Prepend an unconditional checked predicate over bound parameter locals to
   each constrained stub body. Use collection_tmp and collection_guard with a new
   RequireContract builtin, Contract_Precondition fault and Requires obligation.
   Mirror RequireTag in types, collections_guards, checks, lower, eval, emit_quint,
   emit_lean and emit_lean_adv and exhaustive switches including vectors_native.
   Force advanced emission for contract graphs in backend_gate. Emit the new Lean
   fault only when needed, outside the memory-only range (emit_lean_adv:2271-2283).
   Preserve earlier operand faults. No --check-invariants dependency.
8. Store module-owned assumption rows. Print one per imported contract and one
   per call in obligations, in graph then source order. Use
   `SPAN: assumes PATH[.PROC] sha256=HEX [choice=N]` with manifest digest,
   and `SPAN: Requires PATH.PROC` for constrained calls. Keep normal obligations.
   Include type-only imports. Never label assumptions proved. Use caller spans
   for call rows and stub spans for internal checks. Fail closed on lost rows.
9. Keep graph, parser buffers and lookup tables in the syntax arena. Intern
   retained names, spans, hashes and rows in the module arena. Name pointer owners
   in lifetime comments. Check handles, sizes, appends, reserves and map readbacks.
   Reacquire pointers after growth. Publish once on success, refuse on allocation
   failure even without a diagnostic. No named-result cleanup or new threads.
10. Run prebuild after edits, then build:cli before direct checks. Run check and
    obligations before extraction, check existing outputs before regeneration and
    run both freshness commands after. Run the task, safety checker and suite.
    Record actual durations, verdicts, exit codes, complete logs and gaps separately.

## Independent acceptance criteria

* tests/ir_contracts.py orchestrates Python 3.13 stdlib argument arrays with
  per-command logs, status checks and one monotonic deadline under 120 seconds.
  Use isolated Raven output directories, bounded joined workers, one cold-path
  build per needed binary at -o:none, and reuse baseline models and proofs.
  Mirror tests/ir_memory.py:200-223,394-435 and tests/ir_concurrency.py:260-279.
* Named pure root fixture doubles u8 by addition. For 0,1,127,128,255 expect
  0,2,254,0,254 in wrap mode across evaluator, native, Quint and Lean.
  Require ordinary diagnostics for an unsupported body. Test default vendor:example,
  unknown collection, transitive escape, symlink, undeclared real member, duplicate
  key, wrong type/arity, malformed outcome, nonempty writes, slot mismatch, loop
  reuse, core flags and unchanged no-policy behavior. Change requires alone and
  require stale Quint and Lean. Check exact assumptions and no pure-source assumes.
* Add ir/adv_tests/contract_test.odin using load_path and call_proc_with. Use
  a real reader containing unsupported globals. apply sets State.digit to 1,
  allocates new(u32), defers free and assignment of digit 9, calls fetch(7),
  returns 3 early on failure and 7 from the result on success. Expect digit 9
  and no fault either way. Probe fetch(0) and fetch(7 / d) at d=0 after a state
  write in separate entries. Expect Contract_Precondition and Div_By_Zero
  respectively with original state. Give each entry its own manifest count.
  Encode two ready calls as 2*a+b using branches. Require all four results.
* Independent contracts_spec.qnt initializes digit 4, records operation, previous
  state, choices, result, fault and current state. Choose operation and bits with
  oneOf, apply once then idle. Require Veil exhaustion, positive state count,
  exact rows above and counterexamples to unreachability of both fetch outcomes.
  ContractProofs.lean quantifies over initial state and all bits. Prove apply_ok,
  operand_first, requires_rollback and independent_choices by cases and reduction,
  including Except.error and committed-state equality. Require clean definition
  and axiom audits. Coverage is finite harness reachability and extracted theorems.
* Native Odin driver sets a private fixture outcome via a test-only control,
  calls the real fetch for 1,7,255 in both modes, checks the declared relation
  and unchanged control, then compares real apply state, result and live allocation
  count with clean rows. Replay witness inputs, never expected outputs. A bad
  success value 8 for 7 must fail conformance. Samples cannot prove an FFI contract.
* Independently delete defer free and change the failure return to 7 in fresh
  caller copies. Require Memory_Leak with rollback and wrong failure result
  respectively, corresponding native live-count/result divergence, Veil violation
  and unchanged apply_ok failure after re-extraction. Require Lean exit 1 only
  at that theorem with unsolved goals or reduction failure. Reject crashes, timeout,
  import failures, other diagnostics or missing baseline. Keep minimized witnesses.

Add "test:ir-contracts" to [tasks.test] depends in mise.toml and insert exactly

```toml
[tasks."test:ir-contracts"]
description = "Check pure collection imports and caller contracts across IR, Veil, Lean and Odin"
depends = ["test:prepare"]
run = "mise exec -- python3 -B tests/ir_contracts.py"
```

Open scope includes project config, arbitrary predicates, mutable library state,
opaque handles, repeated dynamic choices and verifying library internals against stubs.
The compiler, translator, declared interface and effects, proof tools and FFI remain trusted.

## Gekko gaps

None observed. This slice touches no platform or rendering primitives or shared UI code.

## Implementation evidence

| Surface | Focused result |
| --- | --- |
| Pure collections | Five wrapping inputs agreed across Odin, the evaluator, Quint and Lean. The generated Odin vector driver also compiled and replayed its collection-qualified distinct type. |
| Contract callers | Veil exhausted 17 states and 32 transitions. Separate Rust Quint runs reached both fetch outcomes. Lean audited four theorems over the caller inputs and choice bits. |
| Negative controls | Both caller mutants violated the Veil invariant and failed only `apply_ok` in Lean. Native replay observed one live allocation in the leak mutant and result 7 in the failure branch mutant. The conformance probe refused the bad library success value. |
| Freshness and timing | Both baseline extractions were fresh before the requires-only edit and stale afterward. The focused driver passed in 10.69 seconds with cached Veil checkers. The independent gate is pending. |
