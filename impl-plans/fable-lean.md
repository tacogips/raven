# Adversarial review: Odin to Lean extraction

Independent review of `ir/emit_lean.odin` (with `ir/vectors_lean.odin`, the
`extract-lean`, `check-lean`, `lean-vectors` commands of `ir/cmd`, `raven-lean
prove` and `proofs/GateControllerProofs.lean`). Goal: Odin that passes the
`odin check` gate, is accepted by the frontend, and yields Lean that is invalid
or computes something else than native Odin; and gates that accept what they
must refuse.

## Reproduce

```
mise exec -- bash tests/adversarial/lean/run.sh                # everything
mise exec -- bash tests/adversarial/lean/run.sh l02 l15        # fixtures by name prefix
mise exec -- bash tests/adversarial/lean/run.sh controls       # one group
mise exec -- bash tests/adversarial/lean/probe.sh -e '#eval Fx.f 1' FILE.odin   # one file by hand
```

Groups: `controls sens mutants findings rejected tooling proofs`.

- Exit 1 while any defect below is present, 0 when all are fixed, 2 when the
  harness cannot measure.
- The whole suite needs about 5 minutes on an idle machine. It took 938 s under
  the load of this session, longer than one foreground command may run here, so
  the evidence is four complete runs that together cover every check:

| Run | Result | Exit | Complete log |
|---|---|---|---|
| `controls` | 25 pass, 0 defect, 0 broken | 0 | `.raven/fable-lean.Yr5ud8/run.log` |
| `sens` | 7 pass, 0 defect, 0 broken | 0 | `.raven/fable-lean.EAyQGk/run.log` |
| `mutants` | 3 pass, 0 defect, 0 broken | 0 | `.raven/fable-lean.qvqMHw/run.log` |
| `findings rejected tooling proofs` | 25 pass, 14 defect, 0 broken | 1 | `.raven/fable-lean.Jb9s1l/run.log` |

  Total 57 distinct passes (P0 is in every run), 14 defects, 0 broken, 0 skipped.
  One earlier single run of everything also completed (`.raven/fable-lean.Kr4ql8/run.log`,
  exit 2: it predates two harness fixes, the 14 defects are the same).
- Each run builds `ir/cmd` into its own `.raven/fable-lean.XXXXXX/raven-ir` and
  keeps every generated file there. `.raven/raven-ir`, `.raven/olean`, `proofs/`
  and production sources are never written. `bin/raven-lean prove` is called
  read-only with private `RAVEN_LEAN_SRC` / `RAVEN_LEAN_OLEAN`; its audit uses a
  temporary `.raven/audit/run.*` that it removes. No network.
- Lean 4.36.0, Odin dev-2026-12, darwin arm64.

Method per fixture (`tests/adversarial/lean/fixtures/<name>/`):

1. `odin check case.odin -file -no-entry-point -custom-attribute:raven_checked,raven_wrap`
2. native build (`-o:none`) of `case.odin` + `native.odin`. The program prints
   `name(args) TAB value native Odin computed`.
3. `raven-ir extract-lean case.odin -o Extracted.lean`
4. `lean -DwarningAsError=true` compiles the extraction.
5. `q2l.py` writes one `#eval` check per call. Real Lean evaluates the extracted
   definitions; every call whose value differs is listed with both values.
6. `raven-ir lean-vectors --seed 7 --count 40` + Lean: IR evaluator against Lean.

`documented.tsv` lists calls that trap natively. The expected value there is
the documented fault semantics of `ir/eval.odin`, shown as `documented:`.

## Findings

| ID | Severity | Check | Defect |
|---|---|---|---|
| F1 | HIGH | L2 `l02_namespace_type` | a struct named like the namespace turns `Ns.proc x` into a field projection; wrong value, compiles |
| F2 | HIGH | L3 `l03_namespace_local` | a local or parameter named like the namespace turns `Ns.proc` into a field access; wrong value |
| F3 | HIGH | L4 `l04_local_rename` | the rename of a shadowing local (`a_<id>`) captures a parameter of that name; wrong value |
| F4 | HIGH | L15 `l15_temp_capture` | the temporary `t1` captures a type named `t1`; a state write is lost |
| F5 | HIGH | L16 `l16_static_local` | `@(static)` locals are accepted; hidden state across calls is extracted as a pure function |
| F6 | MEDIUM | T14 | `raven-lean prove` checks a proof against a stale `.olean` when it does not recognise the import line |
| F7 | MEDIUM | PV.early_open | a mutant that opens the gate after one tick survives all 39 theorems |
| F8 | MEDIUM | L8 `l08_keywords` | 13 Lean tokens are not reserved |
| F9 | MEDIUM | L5 `l05_mut_shadow`, L11 `l11_unicode` | the same rename as F3 produces Lean that does not compile |
| F10 | LOW | L10 `l10_generated_names` | names Lean generates for types and derived instances are not reserved |
| F11 | LOW | L13 `l13_core_namespace` | the default namespace can be one of Lean's own (`Function`) |
| F12 | LOW | L18 `l18_always_fault` | procedures that fault on every input are extracted without a diagnostic |
| F13 | LOW | T11 | `check-lean` reports stale for another spelling of the same path |

F1 to F5 are silent: the extraction exits 0, Lean compiles it with warnings as
errors, and the definitions return other values than the Odin program. F8 to
F11 exit 0 from `extract-lean` and fail in Lean. No package of
`tests/ir_corpus` or `examples` has these shapes, so stage 8 does not see them.
For F5 the IR itself holds an ordinary local, so `lean-vectors` cannot help.

### F1 (HIGH) a type named like the namespace

Calls are written `Ns.proc` (`ir/emit_lean.odin:395`). Inside `namespace Gate`
the struct `Gate` is `Gate.Gate`, and Lean resolves `Gate.level` to
`Gate.Gate.level`, the projection, before it looks at the root.

```odin
package gate
Gate :: struct { level: i32, limit: i32 }
level :: proc(g: Gate) -> i32 { return g.level + 1000 }
use_level :: proc(g: Gate) -> i32 { return level(g) }
```

Generated: `def use_level (g : Gate) : Int32 := Id.run do return (Gate.level g)`.
`use_level({1, 5})`: native `1001`, Lean `1`. `use_limit`: native `1011`, Lean `6`.
`use_other` (no field of that name) agrees and is the control. The same happens
with `--module S` for any package that has a struct `S`.
Fix: reject a type whose Lean name equals the namespace, or write calls as
`_root_.Ns.proc` and reserve `_root_`.

### F2 (HIGH) a local named like the namespace

`used_names` (`ir/emit_lean.odin:820`) holds the type names, not the namespace.

```odin
package fx
S :: struct { base: i32, top: i32 }
base :: proc() -> i32 { return 1000 }
by_param :: proc(Fx: S) -> i32 { return base() + Fx.top }
```

Generated: `return (Fx.base + Fx.top)`. `by_param({1, 5})`: native `1005`, Lean
`6`. `by_local(-9)` (a local `Fx := S{...}`): native `1991`, Lean `-17`.
Fix: put `q.ns` into `used_names`.

### F3 (HIGH), F9 (MEDIUM) the rename of a shadowing local is not checked

A local whose name is taken becomes `<name>_<id>` (`ir/emit_lean.odin:836`).
The new name is not looked up.

```odin
capture :: proc(x: i32, a_3: i32) -> i32 {
    a := x
    if x > 0 {
        a := x * 2          // local id 3
        return a + a_3
    }
    return a + a_3
}
```

Generated: `let mut a_3 : Int32 := (x * (2 : Int32)); return (a_3 + a_3)`.
`capture(1, 1000)`: native `1002`, Lean `4`. Parameters are immutable in Lean,
so the shadowing is legal there.
With a local instead of the parameter (`l05_mut_shadow`) Lean answers
`mutable variable 'a_3' cannot be shadowed`. With a non-ASCII name
(`l11_unicode`) the rename is `«δ»_2`, a parse error. `c11_unicode` is the
control without shadowing.
Fix: loop until the name is in neither `used_names` nor the namespace, and
build the suffix inside the quotes.

### F4 (HIGH) a temporary captures a type

`lval` renames value names of the form `t<N>`, `x<N>`, `r<N>`; `ltype_name`
(`ir/emit_lean.odin:129`) does not, and `fresh` does not consult the names in
use.

```odin
t1 :: enum u8 { B, A }
S :: struct { A: t1, n: i32 }
touch :: proc(s: ^S) { s.n += 1 }
set_a :: proc(s: ^S) { touch(s); s.A = .A }
```

Generated: `let t1 := (Fx.touch s); s := t1; s := { s with A := t1.A }`.
`t1.A` is now the field of the returned state. `set_a({B, 0})`: native
`{A, 1}`, Lean `{B, 1}`. `set_plain` (no call first) is the control.
Fix: apply the same test to type names, or make `fresh` skip names in use.

### F5 (HIGH) `@(static)` locals

Global variables are refused (`E_GLOBAL_VAR`, R3). A static local is the same
state and is accepted:

```odin
next_id :: proc(a: i32) -> i32 {
    @(static) calls: i32
    calls += 1
    return a + calls
}
```

Generated: `let mut calls : Int32 := (0 : Int32)`, a pure function.
`next_id(10)` three times: native `11 12 13`, Lean `11 11 11`. This is a
frontend defect; the Quint backend and the IR evaluator inherit it.
Fix: refuse attributes on local declarations.

### F6 (MEDIUM) proofs checked against a stale `.olean`

`raven-lean prove FILE` builds the local modules FILE imports and then runs
Lean with the `.olean` directory on `LEAN_PATH`. A module is rebuilt only when
its import line is recognised (in the shell version: `^import[[:space:]]+`).
Lean accepts leading whitespace.

```
 import proofs.extracted.GateController
theorem sensor_limit : GateController.SENSOR_FAULT = 65000 := rfl
```

T13: with the usual spelling the theorem passes on the original and fails
(exit 1) once the extraction on disk says 64000. T14: with one leading space
it passes (exit 0, `axiom audit ok`) against the 64000 extraction, because the
`.olean` of the earlier build is loaded. Reproduced with the shell script and
with the compiled `bin/raven-lean` that replaced it during this review.
Fix: empty the `.olean` directory before building, or fail when Lean reports
an import that was not built in this invocation.

### F7 (MEDIUM) "the gate only opens after a full arming period" is not proved

`proofs/GateControllerProofs.lean` names this behaviour and proves
`reachable_open_armed`: an open gate has `arm_ticks = 3`. Nothing ties the
counter to three ticks. Mutant of `examples/gate_controller/gate_controller.odin`:

```odin
case .Closed:
    if ev == .Request_Open {
        s.mode = .Arming
        s.arm_ticks = 2        // was 0
```

Re-extracted, all 39 theorems compile with warnings as errors. Witness,
evaluated by Lean: `(run [.Request_Open, .Tick] fresh).map (·.mode) == some
Mode.Open` holds on the mutant and not on the original.
The method kills the other five mutants (`never_open`, `stuck_open`,
`no_fault_count`, and the controls `strict_compare`, `open_unsafe`).
Fix: prove that `step` from `Closed` on `Request_Open` yields `arm_ticks = 0`,
or a trace-level statement (three accepted ticks between `Closed` and `Open`).

### F8 (MEDIUM) Lean tokens missing from `LEAN_RESERVED`

Each of these is an ordinary Odin identifier and a parse error as a Lean
binder (`ir/emit_lean.odin:62`), confirmed one by one with Lean 4.36:

`suffices noncomputable while include meta public nonrec sorry generalizing
coinductive matches seal unseal`

Probed and accepted by Lean: `module private default set all only assert panic
throw is induction cases extern prelude exact intro simp rfl admit lemma
_root_ self main grind omega trivial assumption deprecated unreachable`.
Fix: add them; or write every user identifier as `«name»`, which needs no list.

### F10 (LOW) generated names

`Mode :: enum {Off, ctorElimType}`: `constant has already been declared
'Fx.Mode.ctorElimType'`. A procedure `instInhabitedRec` next to a struct `Rec`,
or `instDecidableEqMode` next to an enum `Mode`, collides with the derived
instance. Probed and fine: members and fields `ctorElim toCtorIdx_ofNat sizeOf
elim default repr injEq ext`, procedure `instReprMode`.

### F11 (LOW) namespace of Lean's core library

`package function` becomes `namespace Function`. Procedures `const` and `comp`
give `'Function.const' has already been declared`. `lean_module_name` only
avoids the names in `LEAN_RESERVED`.
Fix: a fixed outer namespace (`Raven.Function`), or reject known core names.

### F12 (LOW) procedures that cannot succeed

`return a << 40` on `i32` (native result 0; the IR faults by design) extracts
without a diagnostic. `shl_wide_no_fault` is unsatisfiable, and for a state
update built on it Lean proves `tick s = some s' → s'.n = 200` and
`... → s'.n ≠ 200` (`fixtures/l18_always_fault/Vacuous.lean`, no sorry, no
axiom). The constant count is visible in the IR.
Fix: a warning or an error when an obligation is false for a literal operand.

### F13 (LOW) false stale report

Same as F10 of `impl-plans/fable-quint.md`: the header records the path as
typed, so `check-lean $PWD/dir/case.odin FILE` after `extract-lean
dir/case.odin -o FILE` exits 1 with `stale`. It fails closed.

## Controls

| ID | What it shows |
|---|---|
| P0 | `ir/cmd` builds into the run directory |
| C1 | 1721 native calls: `/ % << >>` signed and unsigned at 8 and 64 bits, `MIN`, `MAX`, `* - ~ & \| ~ &~`, narrowing and sign-changing conversions, precedence, `min max clamp` |
| C2 | 119 calls: early return at each depth, shadowing, enum and integer switches, default in the middle, negative labels, short-circuit guards |
| C3 | 470 calls: nested update calls, `return update(...)`, early return after partial writes, state copies, whole-state replacement, nested field paths |
| C4 | 928 native calls and 36 documented faults: zero divisor, `MIN / -1`, shift range, checked overflow at 8, 16 and 64 bits, fault in an argument, a condition, a switch subject and an unused local; a faulted update returns `none` |
| C5 | `--checked` as default: 124 native calls, 7 documented faults, `@(raven_wrap)` still wraps |
| C6 | 64 calls: `return f(s)` in several branches and switch cases, destinations declared before and inside a branch |
| C7 | 21 calls, 2 documented faults: callers declared before faulting callees (pure and state update) |
| C8 | 375 calls: `min max clamp` with crossed bounds at `u64` and `i8` extremes |
| C9 | 28 calls: empty, partial, positional and nested struct literals, enum zero value |
| C10 | 56 calls: user declarations named `not and or ite max LE HAdd Neg instDecidableAnd` do not capture Lean's notation |
| C11 | 8 calls: non-ASCII type, field, procedure, parameter and local names |
| C12 | 62 calls: folded constant expressions, hex / binary / octal literals, typed constants at the `u64`, `i64`, `i8` extremes, `cast(T)x`, `(T)(x)`, unary plus |
| Cn.vec | 4400 generated vectors, 423 of them faults: IR evaluator equals Lean |
| S1–S6 | six `sed` edits of the generated Lean (shift off by one, floor instead of truncating division, a moved fault guard, a relaxed overflow bound, a changed state write, a changed constant) are seen on 2 to 179 calls |
| M2, M3 | 17 `sed` mutants of the Odin of C2 and C3; the re-extracted Lean equals native on every call, 16 change the native output |
| R1–R4 | valid Odin is refused before the emitter: non-exhaustive switches (5), int to enum, enum to enum, bool to int, int to bool, `b8`, `min` and `clamp` on enums, struct `==` (8), globals, `distinct`, `bit_set`, `int`, `u128`, floats, endian types, runes, loops, `defer`, two results, second pointer, returned pointer, arrays, slices, `---`, `&`, labelled `break`, `fallthrough`, generics, `uintptr`, `%%=`, `assert` (30), direct and mutual recursion (2) |
| T1–T10, T12 | extraction is byte-identical three times; `check-lean` accepts the fresh file and reports a one-space edit, appended text, a line before the header, a body edit with a recomputed hash, an extra header line, another `--checked` or `--module`, and a comment-only source change; three directory packages extract deterministically and compile |
| T13 | `raven-lean prove` rebuilds a changed extraction when the import has the usual spelling |
| PV0 | the production proofs compile against a fresh private extraction |

## Checked and not reported

- `Int./` in Lean 4.36 rounds toward negative infinity for a positive divisor,
  which is what `raven_shr_raw_*` needs; `Int.tdiv` / `Int.tmod` truncate (S2
  shows the comparison tells the two apart).
- `(-128 : Int8)` and `(-9223372036854775808 : Int64)` are `-(OfNat n)` with a
  wrapping `OfNat`; the value is right at both extremes (C12).
- `raven_ofint_u64 (x ||| y).toInt` parses as intended (postfix before
  application); C12 and C1 cover it.
- A non-exhaustive switch would make `stmt_returns` (`ir/emit_lean.odin:554`)
  drop the statements after it. The frontend refuses every such switch (R1),
  so the path is unreachable today. It becomes a silent defect the day
  `#partial switch` is admitted.
- The emitter branches for int to enum, bool to int and int to bool
  conversions and for `min` on enums would write ill-typed Lean; all are
  refused by the frontend (R2).
- Native shift by a count >= width is defined in Odin (result 0); the IR
  faults by design (C4, F12).
- `check-lean` hashes only the body, and comment lines are the header. A
  definition hidden in a header line is still caught by the comparison with
  the fresh text (T7).

## Not covered

- The frontend defects of `impl-plans/fable-frontend.md`; Lean inherits them.
- Whether a proof file talks about the extraction at all. A file that defines
  its own `GateController.step` and proves things about it passes the audit;
  only review of the statements can see that.
- Native results at `-o:speed`, platforms other than darwin arm64, Lean
  versions other than 4.36.0.
- `lake` builds and the C ABI path of `raven-lean build`.

## Harness notes

- Production moved its wrappers from `scripts/` to a compiled `bin/raven`
  during this review and adjusted this suite in place (`q2l.pl` became
  `q2l.py` with `CheckHeader.lean.in`). The suite as checked in is the adjusted
  one; all four evidence runs were made after that change.
- `probe.sh` is a development aid and not part of `run.sh`.
