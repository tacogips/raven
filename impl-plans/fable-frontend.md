# Adversarial review: raven-ir frontend, lowering and evaluator

Independent review of `ir/frontend.odin`, `ir/lower.odin`, `ir/checks.odin` and
`ir/eval.odin`. Goal: programs that pass the `odin check` gate of `bin/raven-ir`,
are accepted by the frontend, and evaluate to something other than native Odin.

## Reproduce

```
mise exec -- bash tests/adversarial/frontend/run.sh
```

- Exit 1 while any defect below is present, 0 when all are fixed, 2 when the
  harness cannot measure. Last run: 36 pass, 9 defect, 0 broken, exit 1.
- Complete log: `.raven/fable-frontend.XXXXXX/run.log` (path printed at the end).
- One fixture, side by side:
  `mise exec -- bash tests/adversarial/frontend/try.sh f01_update_decl_scope`

Method per fixture: `odin check case.odin -file -no-entry-point
-custom-attribute:raven_checked,raven_wrap` (the production gate), then a native
build (`-o:none`) of `case.odin` + `native.odin`, then the production frontend
and evaluator through `tests/adversarial/frontend/probe` (built per run into the
run directory, never `.raven/raven-ir`). Outputs must match line for line.

A finding passes once the frontend rejects the program or the evaluator agrees
with native Odin. Each finding fixture carries positive-control procedures; if
one of those diverges the result is BROKEN, not DEFECT.

## Findings

| ID | Severity | Fixture | Defect |
|---|---|---|---|
| F1 | HIGH | `f01_update_decl_scope` | `x := call(s, x)` reads the new, uninitialised `x` |
| F3 | HIGH | `f03_builtin_type_shadow` | package-level `i32 :: i64` is ignored |
| F4 | HIGH | `f04_bool_literal_shadow` | shadowed `true` / `false` stay literals |
| F5 | HIGH | `f05_enum_member_scope` | enum initialiser resolves a member name to a package constant |
| F6 | HIGH | `f06_state_value_alias` | `call(s, s^)` aliases natively, is copied in the IR |
| F2 | MEDIUM | `f02_ret_tmp_capture` | compiler temporary `_ret` captures the user's `_ret` |
| F8 | MEDIUM | `f08_mode_attr` | contradictory overflow-mode attributes accepted |
| F7 | LOW | `f07_const_clamp` | constant `clamp` with `lo > hi` folds differently |
| F9 | LOW | `f09_build_tag` | files excluded by build tags are extracted |

### F1 (HIGH) declaration by update call is in scope for its own arguments

`lower_local_decl` (`ir/lower.odin:1177`) calls `declare_local` before
`lower_update_call` lowers the arguments. In

```odin
shadow_infer :: proc(s: ^S, x: i32) -> i32 {
    if x > 0 {
        x := bump(s, x)   // Odin: the argument is the parameter x
        return x
    }
    return 0
}
```

the argument resolves to the new local, which the evaluator reads as 0.
Native `ret=15 state=15`, evaluator `ret=10 state=10` for `S{10}`, `x = 5`.
The typed form `x: i32 = bump(s, x)` is affected the same way. The plain
initialiser path (`x: i32 = x + s.n`) is correct and is the control.
Fix: lower the call arguments before declaring the destination.

### F2 (MEDIUM) `_ret` temporary captures a user identifier

`lower_return` (`ir/lower.odin:1365`) declares a local named `_ret` in the
current scope and then lowers the arguments. A parameter or outer local named
`_ret` used as an argument of `return update_call(s, _ret)` in a nested scope
resolves to the temporary. Native `ret=15`, evaluator `ret=10`. In the
procedure's top scope the same code is rejected with `E_DUPLICATE_DECL`, a false
rejection with the same cause. Fix: lower the arguments first and give the
temporary a name that is not a valid identifier, or no scope entry at all.

### F3 (HIGH) builtin type names win over package declarations

`resolve_type` (`ir/frontend.odin:473`) and `lower_call` (`ir/lower.odin:755`)
test `int_kind_from_name` (and `bool`) before the package scope. Odin lets a
package redeclare universe names. With `i32 :: i64` and `u8 :: u16`:

- `add(2147483647, 1)`: native `2147483648`, evaluator `-2147483648`
- `u32(u8(0x1234))`: native `4660`, evaluator `52`

Fix: look up the package scope first, or reject a declaration whose name is a
builtin type, `true`, `false`, `nil`, `min`, `max` or `clamp`.

### F4 (HIGH) `true` and `false` are not keywords

`lower_ident` (`ir/lower.odin:364`) maps the names to literals before any
lookup. `true :: false` at package level and a parameter named `false` are both
valid Odin. `yes()` returns native `false`, evaluator `true`; `pick(true, 9)`
returns native `9`, evaluator `0`. Same fix as F3.

### F5 (HIGH) enum member initialisers use the wrong scope

`lower_enum` (`ir/frontend.odin:745`) lowers `B = A + 1` with `lower_expr_const`,
which only knows package constants. Odin resolves `A` to the member above.
With `A :: 10` at package level and `E :: enum u8 {A = 1, B = A + 1, C}`:
native `B = 2, C = 3`, IR `B = 11, C = 12`. Every switch, comparison and cast on
`E` is then wrong. Without the package constant the enum is rejected
(`E_UNKNOWN_IDENT`), which is safe. Fix: resolve earlier members first, or
reject an initialiser identifier that equals a member name.

### F6 (HIGH) state passed by value aliases the state pointer natively

```odin
apply :: proc(s: ^Big, old: Big) -> i64 {
    s.a += 100
    s.b += old.a
    return old.a
}
outer :: proc(s: ^Big) -> i64 {
    r := apply(s, s^)
    return r
}
```

`Big` has six `i64` fields. Odin passes it by reference, so `old` is `s^` and
sees the write to `s.a`. The IR copies the argument (`exec_proc` clones).
Native `ret=101 state=101,103,...`, evaluator `ret=1 state=101,3,...`.
`lower_update_call` only rejects a second bare `s` (`E_STATE_TWICE`); `s^` and
`s.field` of struct type pass. The explicit copy `snapshot := s^` agrees with
native and is the control. This is the "overlapping aliases" row of
`impl-plans/parity.md`. Fix: reject struct-typed arguments of an update call
whose expression reads the state, or require the explicit copy. Measured at
`-o:none` on darwin arm64; the native result depends on the ABI size threshold,
which is one more reason to reject rather than model it.

### F7 (LOW) constant `clamp` with crossed bounds

`lower_builtin` folds `min(max(x, lo), hi)`. Odin folds a constant clamp as
`x < lo ? lo : x > hi ? hi : x`. `clamp(5, 7, 6)`: native `7`, IR `6`; typed
constants `clamp(KA, 120, 110)`: native `120`, IR `110`. The runtime clamp
agrees with native on crossed bounds (controls `runtime_*`). Fix: reject a
constant clamp with `lo > hi` or fold it the way Odin does.

### F8 (MEDIUM) ambiguous overflow-mode attributes

`check_attributes` (`ir/frontend.odin:448`) keeps the last attribute seen and
ignores attribute values. `@(raven_checked) @(raven_wrap)`,
`@(raven_wrap, raven_checked)` and `@(raven_checked = false)` are all accepted
and all end up checked. The mode decides which proof obligations exist, so a
contradictory request should be `E_ATTRIBUTE`.

### F9 (LOW) build tags and platform suffixes are ignored

`load_path` loads every non-test `.odin` file of a directory. A file with
`#+build ignore` (or a non-matching `#+build` / `_windows.odin` suffix) is not
part of the native package but its procedures are in the IR: `ghost()`
evaluates to `2` while native Odin reports `Undeclared name: ghost`. Packages
with per-platform variants of one name are rejected as duplicates. Fix: reject
files with build tags or platform suffixes.

## Controls

| ID | What it shows |
|---|---|
| P0 | the probe builds against the production `ir` package |
| C1 | 38 calls: precedence, wrapping at every width, conversions, shifts with a typed-by-context constant, 64-bit extremes, untyped folding of negative `/ % << >> & \| ~ &~`, all compound assignments |
| C2 | 18 calls: nested scopes and shadowing through plain declarations, a local shadowing a package constant, enum values, alias, implicit selectors, enum and integer switches |
| C3 | 9 calls: nested update calls, copies of the state and of sub-structs, whole-state replacement, early return, `return update_call` |
| C4 | documented faults: rollback on fault, short circuit, shift range, `MIN / -1`, `@(raven_checked)` and `@(raven_wrap)` (expected output, native traps here) |
| R1–R5 | valid Odin outside the fragment is rejected with the documented code (`E_ADDRESS_OF`, `E_LOOP`, `E_SWITCH_NON_EXHAUSTIVE`, `E_PLATFORM_INT`, `E_STATE_ALIAS`) |
| M1–M3 | 26 sed mutants of C1–C3 (operators, shadowing, case labels, alias paths); the evaluator follows native Odin on every one, 22 change the native output |

## Checked and not reported

These were examined and are not defects:

- Faults where native Odin traps or defines another result (zero divisor,
  `MIN / -1`, shift count >= width). The fault semantics are documented in
  `ir/eval.odin`.
- Programs the frontend accepts but `odin check` rejects (assignment to a
  parameter, calling a local that shadows a procedure, mixed positional and named
  struct literals, typed constant overflow such as `u8(i32(300))`, untyped `~`,
  signed shift counts). The gate in `bin/raven-ir` stops them. They do reach the
  evaluator through `ir.load_path` or `RAVEN_IR_NO_ODIN_CHECK=1`.
- Valid Odin that is rejected loudly: `x := x` on a parameter, enum initialisers
  naming earlier members, `0d` literals, positional partial literals.
- Evaluator value aliasing: every store, argument, return and literal clones;
  no shared struct storage was found.

## Not covered

- `ir/json.odin` and the Quint and Lean extractors.
- Native results at `-o:speed`, and platforms other than darwin arm64.
- Out-of-range enum values injected through the evaluator API (a switch without
  a default then falls through and returns a zero value).
