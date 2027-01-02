# Advanced IR contracts for observations and JSON

## Evidence and user journey

At c2487ce4de67 the scan counts (188 formatting, 42 JSON) indicate demand only.
No new coverage count is inferred. The checked-in implementation has these gaps.

* Directory discovery treats a collection as an unsafe relative component after
  the spec exception (ir/pkg_imports.odin:454-470,516). Direct input admits only
  the annotation import (ir/frontend.odin:703-707,729-745). Keep core's E_IMPORT
  at the import, including ir/ir_test.odin:793 and tests/ir_corpus/invalid/effects_declarations.odin:3.
* ir/lower.odin:1628-1640,1707 handles expression statements and locals without
  these contracts. ir/checks.odin:223-249,337-353 collects fault and allocation
  obligations. ir/cmd/main.odin:92-96 prints kind, procedure, span and type.
* ir/eval.odin:641-664,712-728,1132-1160 copies parameters, executes even unused
  initializers and commits on no fault. ir/emit_quint.odin:1239-1249 and
  ir/emit_lean_adv.odin:1277-1286 already propagate initializer faults.
  tests/ir_memory.py:166-210 covers cleanup, audits and Veil verdicts without JSON.
* Pinned Odin core/encoding/json/unmarshal.odin:226,1294-1299,1733-1744 writes
  fields/elements incrementally. An error can follow a write. Lines 18-26,1326-1332
  expose allocated error detail. parser.odin:46-81 and types.odin:63-72,101-118
  return an owned Value or nil on failure. marshal.odin:155-171 returns builder
  bytes on success and destroys failed storage. cli/builds_odin.odin:135-138 uses
  the status pair but also consumes bytes and a map, beyond this slice.

After mise run build:cli, run bin/raven ir check --fragment=advanced PACKAGE,
then obligations and dump with identical arguments. Inspect assumption sites and
trailing choice parameters. Run extract-quint and extract-lean with the same
fragment and -o FILE, then check-quint and check-lean against those files.
Supply all choices from a separate harness or evaluator call. Keep native compiler
checking enabled. No new flags, IR variants, checker, package or kernel changes.

## Contract and exact interface

Keep all new helpers @(private) in ir/oracle_*.odin. Reuse existing imports and
representation. No translating core source, invoking codecs during extraction,
global choice stream, random evaluator defaults or new exported procedures.
Accept ordinary quoted "core:fmt" and "core:encoding/json" in advanced only,
default bindings fmt and json or explicit identifiers. Store per Package_File
in a separate alias table. Check both orders against local imports, spec and
other aliases. Reject using, attributes, blank, duplicate and ambiguous bindings
with E_IMPORT. Match a direct period selector only in the active file after
local/parameter shadow checks (ir/pkg_scope.odin:16-29,103-115). Unrelated
same-spelled packages and locals keep normal resolution. No cross-file inference.
Reject unsupported resolved calls at their source with E_UNSUPPORTED_SYNTAX and
qualified symbol, unsafe address uses with E_BORROW_ESCAPE. Keep precise existing
expression/type errors. Fail closed on unsupported selector uses and call shapes.

### Formatting

Accept standalone fmt.print, println, printf, printfln, eprint, eprintln, eprintf,
eprintfln. Ignore only the returned byte count. Require a bounded string literal first
for formatted forms. Allow positional pure expressions of bool, fixed integer,
declared enum, bounded byte string, plain records and fixed arrays of these.
Use normal expression lowering, including bounds, overflow, division and short
circuiting. Reject implicit effects, user formatters, procedure values, pointers,
mutable views, explicit any, expansion, named options and use of the count.
For each argument in source order emit hidden_value (ir/defer_lower.odin:145-156)
at the original statement inside its branch. Never hoist, fold away or evaluate
twice. First reached fault aborts as usual. Successful observation preserves
state, owners and borrows. No claim about text, I/O success, timing or output.

Support x := fmt.tprintf("literal") only for a decoded printable ASCII literal
without percent, at most 32 bytes, no further arguments. Lower to the exact
collection_bytes_literal (ir/collections_bytes.odin:8-38). Restrict x to local
read-only comparison, length or printing, with no escape, mutation or allocator
reset. Assume successful temporary storage through last use (core/fmt/fmt.odin:236-240).
Refuse bprintf (writes caller storage), aprintf (owned result), other formatting,
dynamic formats for tprintf, and deferred observations.

### JSON

One direct outer-body JSON declaration per ordinary non-generic entry procedure.
Forbid calls to such procedures from translated code, including self calls, defaults,
linked dependencies and pointer specializations. Other procedures may coexist.
Reject nested, deferred, repeated or loop sites. This makes each execution use a
fresh independent choice supplied by its caller, even across repeated steps.
No shared pointer lowering or overlapping borrows in these procedures. Permit
ordinary leading state, value arguments, read-only byte inputs and scoped new/free.
Accept these forms with fresh identifiers, no options or custom callbacks.

* err := json.unmarshal(data, &tmp) where data is a read-only []u8 parameter
  or whole local fixed u8 array view a[:]. Require an earlier explicit tmp: T
  in the same scope, mutable, private, unaliased and address never otherwise taken.
  T is bool, a supported fixed integer, a fixed-backed enum with zero member,
  a plain value struct or fixed array recursively containing only those types.
  Require enum values to remain declared members as an explicit contract.
  No owning strings in decoded storage. Use fixed byte arrays there.
  Append (rvnFailed: bool, rvnDecoded: T). Assign tmp = rvnDecoded on BOTH
  paths. Failure permits any typed partial result including old tmp. There is
  no direct state write. Only caller code decides what to publish.
* v, err := json.parse(text) accepts the same bytes or a bounded string.
  Require immediate defer json.destroy_value(v). Permit one optional subsequent
  b, matched := v.(json.Boolean) comma-ok projection. Append (rvnFailed: bool,
  rvnIsBool: bool, rvnBool: bool). matched = !rvnFailed && rvnIsBool and
  b = matched && rvnBool. All other successful values collapse to unmatched.
  This covers arbitrary trees observationally without representing or traversing one.
* buf, err := json.marshal(value) accepts pure T above and bounded strings.
  Require immediate defer delete(buf). Append (rvnFailed: bool, rvnSize: u64).
  Allow one optional following n := u64(len(buf)). Lower to zero on failure
  and rvnSize on success. Overapproximate all possible native lengths with u64.
  All byte sequences of equal length are observationally equivalent here.
  Refuse indexing, escaping, rebinding or copying either opaque handle.
  Validate exact unshadowed cleanup and unique use statically. Erase matched
  acquire/release pairs under the documented nil-safe release assumption.
  Missing, duplicate or wrong release is E_DEFER. Do not erase caller defers.

For all three allow err only in err == nil and err != nil, lowering respectively
to !rvnFailed and rvnFailed. Enforce these use restrictions by AST identity and
scope, conservatively rejecting shadowing and unrecognized uses. Never expose
a fake bool as an Odin error or a dummy tree. Evaluate input expressions once
before binding any result. For a bare slice or a[:] validate the read-only
binding and full range directly, avoiding a stored slice local. Use hidden_value
for computed inputs. A JSON error is an ordinary return path, never an IR fault.
Caller writes on that path persist. Existing LIFO cleanup precedes leak checks
on returns and fallthrough (ir/defer_lower.odin:59-72,129-142). A real IR fault
rolls back staged state. No guarantee of unwinding after a fault.

Assume terminating library calls, default behavior without registered hooks,
no mutation outside designated output, valid typed storage, successful cleanup
and an enclosing request arena reclaimed after all uses, including allocated
error details. No custom allocator arguments. Native fixtures own and reset that
arena after copying observables. Leak proofs concern tracked caller allocations
on normal exits including JSON errors. They exclude library internals, opaque
handles discharged syntactically and error-detail storage within the arena.

Append Obligation_Kind members Fmt_No_State_Write, Fmt_Temp_Valid,
Json_Unmarshal_Arbitrary_Post, Json_Parse_Arbitrary_Value,
Json_Marshal_Arbitrary_Bytes, Json_Arena_Reclaimed and Json_Opaque_Released.
Keep a module-owned per-procedure list of site obligations, collected once by
collect_proc_into alongside expression walks, including zero-argument calls.
Use bool as predicate type except T for unmarshal. Emit the format frame
assumption for all formatting, temp additionally for tprintf, operation and
arena for JSON, release additionally for parse/marshal. Preserve dump output
via ir/json.odin:313-316,382-386. Fail the obligations command on allocation error.

Keep ir.call_proc(m, name, state, args, allocator) -> (Value, Fault, bool)
and both existing variants. State remains separate. Append choices after source
value arguments in args and in both emitted signatures. Reserve rvn choice names
against capture. Reject missing, surplus or invalid choices with ok=false before
effects in both evaluator paths. Validate tags, 0/1, width, enum membership,
field order/count and fixed length recursively. Quint drivers constrain domains
and Lean proofs use typed parameters with existing validity predicates as needed.
Model-only vectors include choice parameters. Refuse --native for modules with
oracle calls before writing files (synthetic arguments and print output would
invalidate the native protocol). Provide independent native differential tests.

## Acceptance and independent witnesses

Use tests/ir_oracles.py with small inline fixture sources, separate hand-written
Quint and Lean text and a native Odin runner in a unique .raven directory.
Use Python 3.13 standard library, foreground argv arrays, bounded timeouts and
complete logs with status, seed, elapsed time and paths. Target under 120 seconds
including preparation. Reuse prepared tools and a single checked -o:none native
runner importing baseline and renamed mutants. No live services or downloads.

1. State has one bool saved. apply(s: ^State, data: []u8) -> bool allocates
   p := new(u32), defers free(p), decodes into a local bool and returns false
   on error. Otherwise set s.saved = tmp and return true. Independent relation
   from publish-on-success is (old,false) on failure and (decoded,true) otherwise,
   fault empty in both. Exercise all eight old/error/payload combinations in
   call_proc including conflicting error payload. Reject malformed choices.
   Test a two-field partial write, fixed array, enum, integer limits, parse true,
   non-bool and failure, marshal zero/error and arbitrary success lengths including 0 and max(u64),
   and bounded string input.
2. Compare real Odin with evaluator using concrete bytes true, false and malformed
   input, plus a typed aggregate with a bad later element. Independently observe
   native status and post-target in a separate probe. Feed these into the model,
   compare all returned fields and state to the relation. Never derive actual
   outputs from expected records. Test real parse and marshal successes and
   parse failure. Marshal error may be synthetic. Capture stdout/stderr separately.
3. Cover all eight print names, empty print, alias isolation, 32/33-byte boundary,
   zero divisor in a later argument after staged mutation, bad index and untaken
   branch. Require Div_Nonzero plus frame obligations, Div_By_Zero or Index_OOB
   with old state on fault, unchanged state on success. Test ordinary core refusals,
   unsupported symbols, callback/allocator options, spread, count use, bad target,
   alias/shadow, tree/byte escape, missing release, multiple sites and native refusal.
4. Import fresh extraction into a one-step Quint harness with terminal idle,
   nondet old, failed and decoded booleans, constant byte input, prev, op, choices,
   returned, fault and current. Check the relation and no fault with bin/raven quint
   verify SPEC --backend veil --invariant safe --verbosity 2 to graph exhaustion.
   Require exit 0, explored graph and no violation. Refute unreachable success
   and failure separately with actual traces. Check log argument faults as well.
5. Compile fresh Lean with warnings fatal, audit-file defs and run bin/raven-lean
   prove on independent imports. Require audited apply_contract for arbitrary
   state, bytes, failed and decoded, plus parse_projection, marshal_status,
   log_preserves and log_fault (Except.error and committed old state).
   Proofs cover emitted definitions under assumptions. Veil covers finite inputs.
6. Re-extract two single-site source mutants separately. Insert s.saved = !s.saved
   before error return (failure changes state). Move defer free(p) below the
   error branch (failure gives Memory_Leak and rollback). Require evaluator and
   Veil evidence (verify exit 1) for those exact failures, named safe counterexamples with
   failed=true, and identical Lean proofs failing only at apply_contract with
   exit 1 and a proof mismatch. Native malformed replay detects the first by state,
   second by one extra outstanding u32 allocation versus baseline with identical
   input before arena reset. Keep clean logs,
   minimize witnesses and retain regression traces under tests when promoted.
   Reject missing baselines, surviving mutants, unrelated diagnostics or timeouts.

## Task and implementation order

Add "test:ir-oracles" to [tasks.test] depends in mise.toml and insert exactly

```toml
[tasks."test:ir-oracles"]
description = "Check formatting observations and JSON oracle contracts across Odin, IR, Veil and Lean"
depends = ["test:prepare"]
run = "python3 -B tests/ir_oracles.py"
```

1. Establish negative and native baselines. Add ir/oracle_imports.odin with
   small hooks in pkg_imports.odin and frontend.odin. Leave stdlib files untouched.
2. Add ir/oracle_contracts.odin, metadata on Proc_Decl in types.odin, collection
   hooks in checks.odin and checked error handling in cmd/main.odin. Add
   oracle_sites: [dynamic]Obligation and oracle_arity: int to Proc_Decl.
   The last oracle_arity locals of the parameter prefix identify choices. Set
   m.value_extensions on use for advanced emission (backend_gate.odin:55-63).
3. In ir/oracle_json.odin preflight outer declarations during signature resolution
   before frontend.odin:1852. Resolve explicit target type, use add_param, keep
   AST site identities in syntax scratch, hide synthetic parameters from source
   lookup at lower.odin:1447 and reject incoming call edges before analysis.
4. Add ir/oracle_fmt.odin and JSON lowering hooks at statement, declaration,
   comparison and defer dispatch. Use existing locals, assignments and guards.
   Add ir/oracle_eval.odin validation hooks in eval.odin and native refusal at
   vectors_quint.odin and vectors_lean.odin entry points. Keep other APIs intact.
5. Use module allocator for persistent records, scratch for AST references,
   checked growth and map insertions, lifetime comments and fail-closed refusal.
   Test allocation failures. No new threads. Run prebuild after each edit.
6. Implement the acceptance driver. Run existing freshness gates before extraction
   (tests/ir_memory.py:391-392), check both fresh outputs, run the task, safety
   checker and mise run test. Record measured times and gaps separately.

## Gekko gaps

None. No platform, rendering or input work and no duplicated product code observed.
Open work includes general formatting, owned decoded strings, serialized byte
content inspection, dynamic trees, multiple calls and automatic interprocedural choices.
