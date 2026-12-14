# Advanced stage 12: concrete generics (monomorphization)

Scope: Odin frontend, IR, JSON and evaluator only. No Quint or Lean emitter was touched (the coordinator adds them in
the main checkout). `tests/parity_native` is unchanged; package 07 is read through the real `core:odin/parser`.

## Result

| Gate | Command (from the worktree root) | Result |
| :--- | :--- | :--- |
| Stage 12 gate | `mise exec -- bash tests/adv_stage12.sh` | PASS: 42 unit tests (stages 10-12), 2 golden snapshots, 5 invalid files / 26 exact diagnostics, source mutants |
| Stage 11 regression | `mise exec -- bash tests/adv_stage11.sh` | PASS (goldens unchanged) |
| Stage 10 regression | `mise exec -- bash tests/adv_stage10.sh` | PASS (goldens unchanged) |
| Stage 6 regression | `mise exec -- bash tests/stage6_ir.sh` | PASS |
| Native corpus | `mise exec -- bash tests/parity_native/run.sh` | PASS (unchanged) |

`mise run test` was not run (this copy only has the stage 6 dependencies). New code: `ir/mono.odin`,
`ir/adv_tests/stage12_test.odin`, `tests/adv_stage12.sh`, `tests/adv_corpus/stage12/`.

## Supported fragment (advanced fragment only; the core fragment still reports `E_POLYMORPHIC`)

* Parametric structs `S :: struct($T: typeid, $N: u32) {...}`, applied in any type position and in aliases
  (`Buf4 :: S(u32, 4)`), also nested (`Pair(T, [N]T)`). Constant parameters have a fixed-width integer type.
* Polymorphic procedures, pure or `^State` updating (also as statements, `x := f(s, ..)`, `return f(s, ..)`), whose `$`
  names are bound by explicit compile-time parameters (`$T: typeid`, `$N: u32`, passed first as `f(u8, x)`) or inferred
  from argument types: `x: $T`, `^S($T, $N)`, `S($T, $N)` by value / `#by_ptr`, `[$N]$T` (N becomes an untyped
  constant), `[]$T`, nested patterns. `T(x)` conversions and `N` in bodies work; generic calls generic; a generic can be recursive
  (each instance is its own recursive group with its own `spec.decreases`/`spec.bound`).
* The generic itself is never lowered: only instances exist in the IR.

## Naming and provenance (for the emitters)

* Name: `<generic>__<arg>__<arg>`; types by `mangle_type` (`u32`, `bool`, struct/enum name, `arr4_u8`, `slice_u32`), constants
  in decimal (`m3` for -3). Arguments are in the order the `$` names first appear (struct: parameter order; procedure:
  parameter list, then results). Unique and deterministic. Structs are in dependency order, procedure instances after the
  ordinary procedures in order of first use (bodies are lowered by a worklist after the ordinary bodies).
* `Struct_Decl.mono` and `Proc_Decl.mono` (`Mono_Info{origin, params, args, site}`); JSON keys `generic_origin`,
  `mono_params`, `mono_args` (type_string / decimal), `instantiated_at`. Absent for ordinary declarations, so every
  earlier snapshot is byte-identical.
* Callers refer to instances by their mangled names (`Call`, `Call_Stmt`, `Update_Call`, `Call_Site.callee`); types in JSON
  carry the mangled struct name (`Bounded_Buf__u32__4`).
* Diagnostics inside an instance keep the generic's source position and append
  `[in instantiation of 'buf_total(i16, 3)' at file:line:col]`. Identical code+position from several instances is reported once.
* Every width is concrete: `acc: T` is `u16` in `twice__u16` and `i8` in `twice__i8`, so checked arithmetic faults per instance
  (corpus 07: the same raw values sum in `u32` and fault `Overflow` in `i16`).

## Fail-closed cases

| Code | Where |
| :--- | :--- |
| `E_GENERIC_WHERE` | `where` on a parametric struct or polymorphic procedure |
| `E_GENERIC_SPEC` | `$T/Spec`, `typeid/Spec`, non-integer or non-type compile-time parameter (`$N: bool`, `$F: proc(..)`), defaults, bare `S` without arguments, a `$` name that no argument determines (also: only untyped constants such as `id_t(5)`) |
| `E_GENERIC_UNINSTANTIATED` | a generic with zero instantiations (also one used only by another unused generic); not added when its declaration was already rejected |
| `E_TYPE_MISMATCH` | conflicting inference (`clamp_t(a_u32, b_u16, ..)`, message cites both sites), explicit type that disagrees with the arguments, constant of the wrong type |
| `E_MONO_CYCLE` | a struct that needs itself (`W(W(T))`, mutual `A(T)`/`B(T)`), or polymorphic recursion that keeps creating new instances beyond `MAX_MONO_DEPTH` (16) |
| `E_MONO_DEPTH` | nesting deeper than 16 without a repeating generic, or more than `MAX_MONO_INSTANCES` (128) |
| `E_MONO_COLLISION` | the mangled name equals a user declaration or another instance's mangled name |
| `E_ARITY`, `E_CONST_RANGE`, `E_ARRAY_LEN`, `E_UNKNOWN_*`, `E_FLOAT`, ... | bad arguments of an application or call |
| existing codes | procedure groups `E_UNSUPPORTED_SYNTAX`, `when` on types `E_WHEN` (reported per instance), runtime `typeid` `E_UNSUPPORTED_TYPE`, proc-typed parameters `E_PROC_VALUE` |

Ambiguity is never resolved silently: inference needs a typed argument for every `$` name; a second binding must agree.
`E_GENERIC_AMBIGUOUS` was not added (the plan table has no such code): conflicts are `E_TYPE_MISMATCH`, undetermined names
are `E_GENERIC_SPEC`.

## Implementation notes

* `Entry_Kind.Generic_Struct` / `Generic_Proc` are classified in `collect_value_decl` (advanced only). The parser sets
  `Proc_Type.generic` only for some forms (not for `^S($T, $N)` alone), so `proc_is_generic` scans the parameter types.
* `A :: G(args)` is `.Unknown` until first use, then an alias if `G` is a parametric struct (a constant otherwise).
* Instances are ordinary `Entry`s (`subst`, `inst`) lowered by the existing `resolve_signature` / `lower_struct` /
  `lower_proc_body` under `Ctx.subst`. `resolve_type`, `lower_ident`, `lower_call` and `lower_expr` consult it.
* `Module.procs` and `Module.structs` are reserved up front (`entries + MAX_MONO_INSTANCES`): instances are created in the middle
  of lowering other bodies and the lowering code holds pointers into these arrays, so they must never move. Exceeding the capacity is
  `E_MONO_DEPTH`.
* Call sites are cached per `(call node, enclosing instance)`; an argument is lowered once speculatively to learn its type
  (duplicate diagnostics merge in `finish_diags`). A failed instantiation suppresses `E_MISSING_RETURN` in the caller (it
  was already reported).

## Tests

* `ir/adv_tests/stage12_test.odin` (13 tests): corpus 07 names/provenance/JSON, documented vectors, 3000-vector differential
  vs the native build (clamps, pushes with full buffers, totals with overflow predicted from the native values),
  per-instance width fidelity, six source mutants (wrong width, off-by-one capacity, different N, too small bound, unused
  generic, unused alias), the stage 12 valid corpus (1500-vector differential vs native: pairs, state update through
  `^Pair($A, $B)`, generic calling generic, `[$N]$T`, `[]$T`, explicit `$T`/`$N`, recursive generic with
  `Bound_Exceeded` per instance, nested struct instances), 46 inline rejections with exact code and position, instantiation
  notes, no leaks, core fragment unchanged.
* `tests/adv_corpus/stage12/{valid,invalid,golden}`; the invalid files are cross-checked against the real Odin compiler
  (`// odin-check: fails` where Odin rejects them too).
