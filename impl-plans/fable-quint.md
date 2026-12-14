# Adversarial review: Odin to Quint extraction

Independent review of `ir/emit_quint.odin` (with `ir/vectors_quint.odin` and the
`extract-quint`, `check-quint`, `quint-vectors` commands of `ir/cmd`). Goal:
Odin that passes the `odin check` gate, is accepted by the frontend, and yields
Quint that is invalid or computes something else than native Odin.

## Reproduce

```
mise exec -- bash tests/adversarial/quint/run.sh            # everything, about 6 minutes
mise exec -- bash tests/adversarial/quint/run.sh q26 q19    # fixtures by name prefix
mise exec -- bash tests/adversarial/quint/run.sh tooling    # determinism and check-quint
```

- Exit 1 while any defect below is present, 0 when all are fixed, 2 when the
  harness cannot measure.
- Last run: 60 pass, 10 defect, 0 broken, 0 skip, exit 1, 342 s.
  Complete log: `.raven/fable-quint.hVRCbC/run.log` (the run directory also
  holds every generated `.qnt`, native output and raw REPL transcript).
- Each run builds `ir/cmd` into its own `.raven/fable-quint.XXXXXX/raven-ir`.
  `.raven/raven-ir`, production sources and other tests are never written.
  No Apalache, no TLC, no network.

Method per fixture (`tests/adversarial/quint/fixtures/<name>/`):

1. `odin check case.odin -file -no-entry-point -custom-attribute:raven_checked,raven_wrap`
2. native build (`-o:none`) of `case.odin` + `native.odin`. The program prints
   `<Quint expression> TAB <value native Odin computed, in Quint syntax>`.
3. `raven-ir extract-quint case.odin -o <mod>.qnt`
4. `quint typecheck <mod>.qnt`
5. `quint repl -r <mod>.qnt::<mod>` evaluates every expression, once with
   `--backend rust` and once with `--backend typescript`. The printed values are
   compared textually with the native column.
6. `raven-ir quint-vectors --seed 7 --count 40` + `quint test`: IR evaluator
   against Quint.

`documented.tsv` lists calls that trap natively. The expected value there is the
documented fault semantics of `ir/eval.odin`, shown as `documented:` in a diff.

## Findings

| ID | Severity | Fixture | Defect |
|---|---|---|---|
| F1 | HIGH | `q26_param_capture` | renamed parameter `p_x` captures the package constant `p_x`; wrong value, typechecks |
| F2 | MEDIUM | `q19_rollback` | a faulted state update returns the partially written state |
| F3 | MEDIUM | `q05_param_rename` | renaming produces two parameters named `p_x` |
| F4 | MEDIUM | `q03_builtin_names` | 28 Quint builtin names are not reserved |
| F5 | MEDIUM | `q01_single_member_enum` | an enum with one member becomes a type alias |
| F6 | LOW | `q10_type_ctor_clash` | struct `Color_Red` collides with constructor `Color_Red` |
| F7 | LOW | `q09_unicode` | Unicode identifiers are copied into Quint |
| F8 | LOW | `q02_module_keyword` | package name `val` becomes `module val` |
| F9 | LOW | `q25_module_option` | `--module 9lives` is not validated |
| F10 | LOW | `tooling` | `check-quint` reports stale for another spelling of the same path |

F1 is the only silent one: the module typechecks and returns a wrong value.
F3 to F9 exit 0 from `extract-quint` and fail at `quint typecheck`.

### F1 (HIGH) parameter renaming captures a package constant

`emit_proc` (`ir/emit_quint.odin:810`) renames a parameter that collides with a
module-level name to `p_<name>` and does not check the new name.

```odin
x :: 5
p_x :: 100
add :: proc(x: i32) -> i32 {
    return x + p_x
}
```

Generated:

```
pure def add(p_x: int): { ret: int, fault: bool } = {
  val t2 = (p_x + p_x)
```

`add(1)`: native `101`, Quint `{ fault: false, ret: 2 }` on both evaluators.
`plain(1)` in the same fixture (no rename) agrees and is the control.
Fix: pick a fresh name by looping until it is in neither `q.taken` nor the
parameter set, or reject the collision with `E_DUPLICATE_DECL`.

### F2 (MEDIUM) no rollback in the result of a faulted update

`ir/eval.odin` commits the new state only when no fault happened. The generated
definition returns `st: <last frame>.st` unconditionally
(`ir/emit_quint.odin:833`), and `fault_frame` keeps the writes made so far.

```
risky({ x: 1, y: 8 }, 0).st   documented { x: 1, y: 8 }   Quint { x: 7, y: 8 }
outer({ x: 5, y: 8 }, 0).st   documented { x: 5, y: 8 }   Quint { x: 1, y: 8 }
```

The header comment says fields other than `fault` are meaningless on a fault,
and nested calls inside the module do check `fault`. A hand-written action
`s' = risky(s, d).st` still commits a half-applied update without any error.
`quint-vectors` only asserts `.fault == true`, so no existing test sees it.
Fix: return `st: if (last.fault) state_in else last.st`.

### F3 (MEDIUM) two parameters with one name

Same rename as F1. `sub :: proc(p_x: i32, x: i32)` with a package procedure `x`
gives `pure def sub(p_x: int, p_x: int)` and `QNT101 Conflicting definitions
found for name 'p_x'`. The reverse order `(x, p_x)` yields `(p_x, p_p_x)` and
is the control.

### F4 (MEDIUM) Quint builtins missing from `RESERVED`

Quint refuses to redefine a builtin (`QNT101 Built-in name ... is redefined`),
for definitions and for parameters. Missing from `RESERVED`
(`ir/emit_quint.odin:66`), each confirmed by `quint typecheck`:

`eq neq item field fieldNames tuples isFinite getOnlyElement allLists
allListsUpTo setToMap iadd isub iuminus imul idiv imod ipow ilt igt ilte igte
assign expect actionAll actionAny variant matchVariant`

`eq`, `item`, `field` and `expect` are ordinary Odin procedure and parameter
names. Probed and not builtins: `repeated`, `generate`, `ite`.

### F5 (MEDIUM) single-member enum

`Only :: enum u8 {A}` is emitted as `type Only = Only_A`
(`ir/emit_quint.odin:980`). Quint reads that as an alias: `QNT404 Type alias
'Only_A' not found`. Fix: always write the leading bar, `type Only = | Only_A`.

### F6 (LOW) type name equals a generated constructor

Enum `Color {Red, Green}` and struct `Color_Red` are unrelated in Odin. The
constructor `Color_Red` and the type `Color_Red` conflict in Quint (`QNT101`).
`claim` covers constructors, constants and procedures but not type names.

### F7 (LOW) Unicode identifiers

`fläche :: proc(breite: i32, höhe: i32)` with a local `δ` and a field `größe`
passes the gate and the frontend. The names are copied verbatim:
`token recognition error at: 'ö'`. Fix: reject or encode non-ASCII names.

### F8, F9 (LOW) module name is not checked

`package val` gives `module val {` (`ir/emit_quint.odin:1019`), a keyword.
`--module 9lives` gives `module 9lives {`. Fix: validate the name against the
Quint identifier grammar and keywords, for both sources.

### F10 (LOW) false stale report

The header records the path as typed. `check-quint $PWD/dir/case.odin FILE`
after `extract-quint dir/case.odin -o FILE` exits 1:

```
stale; tests/adversarial/quint/fixtures/c03_state/case.odin no longer produces this text
  first difference at line 3:
    file:  // source: tests/adversarial/quint/fixtures/c03_state/case.odin
    fresh: // source: /Users/.../tests/adversarial/quint/fixtures/c03_state/case.odin
```

The source is unchanged. It fails closed, so it is only a usability defect.
Fix: record a path relative to the package, or leave the label out of the
comparison.

## Controls

| ID | What it shows |
|---|---|
| P0 | `ir/cmd` builds into the run directory |
| C1 | 1721 native calls: `/ % << >>` signed and unsigned at 8 and 64 bits, `MIN`, `MAX`, `* - ~ & \| ~ &~`, narrowing and sign-changing conversions, precedence, `min max clamp` with crossed bounds |
| C2 | 119 calls: early return at each depth, shadowing, enum and integer switches, default in the middle, negative labels, short-circuit guards |
| C3 | 470 calls: nested update calls, `return update(...)`, early return after partial writes, state copies, whole-state replacement, nested field paths |
| C4 | 928 native calls and 36 documented faults: zero divisor, `MIN / -1`, shift range, checked overflow at 8, 16 and 64 bits, fault in an argument, a condition, a switch subject and an unused local |
| C5 | `--checked` as default: 124 native calls, 7 documented faults, `@(raven_wrap)` still wraps |
| Cn.vec | 365 generated vectors: IR evaluator equals Quint (`quint test` exit 0) |
| S1, S2 | editing the generated Quint (`a / b + 1`, truncating instead of floor shift) changes 39 and 9 of 44 call tuples |
| RN1 | `quint run`, hand-written driver, 300 samples x 30 steps, both backends: every field stays in its Odin range, no fault |
| RN2 | the same run with `wrap_i32` replaced by the identity reports `[violation]`, exit 1 |
| M2, M3 | 17 sed mutants of C2 and C3; Quint follows native Odin on all, 16 change the native output |
| E1–E8 | helper parameter names as package names, use before declaration, parameterless procedures (`pure val`), lower-case types, names the extractor uses itself (`st ret done fault f0 t1 state_in l1_x wrap_i32 div_trunc module all`), struct literals, a procedure named like the module, enum values `-128`, `127`, `2^64-1` |
| R1–R11 | valid Odin is rejected before the emitter: variadic `min`, int to enum, defaults and named arguments, tuple assignment, `_ =`, if/switch init, named results, ternary, ranges, `%%`, `transmute`, bit operators on bool, rune literals, update-call results into fields, result-less calls, enum ordering, bool to int, duplicate enum values, enum without zero |
| T1–T4 | extraction is byte-identical three times; `check-quint` exit 0 fresh, exit 1 `edited by hand` after a one-space edit, exit 1 `stale` after a source change |
| T6 | `tests/ir_corpus/valid/pkg_two_files` and `examples/gate_controller` extract deterministically and typecheck |

## Checked and not reported

- Quint `/` and `%` truncate toward zero on both evaluators (`-7 / 2 = -3`,
  `-7 % 2 = -1`), which is what `div_trunc` and `rem_trunc` assume.
- Shadowing a module-level name by an operator parameter is legal in Quint
  (E1), so only the `p_` rename path of F1 and F3 is unsafe.
- The emitter branches for enum ordering and bool to int conversion are
  unreachable today (R10). An int to enum conversion would emit an integer
  where a constructor is needed; it is rejected by the frontend as well.
- Native shift by a count >= width is defined in Odin (result 0); the IR faults
  by design.

## Not covered

- TLC and Apalache. Two risks to measure there: `\div` and `%` are floored in
  TLA+, so `div_trunc(-7, 2)` may be `-4`; TLC integers are 32-bit while the
  helpers use `2^64`.
- The frontend defects of `impl-plans/fable-frontend.md`; Quint inherits them.
- Native results at `-o:speed`, platforms other than darwin arm64.
- Else-if chains deeper than the fixtures (parser depth of the nested output).
