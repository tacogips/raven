# Adversarial review: advanced fragment (stages 10–14), frontend, IR and evaluator

Independent review of `ir/{advanced,advanced_loops,borrow,borrow_lower,mono,eval,json}.odin`
as they stand after stage 14. Goal: programs that pass the production `odin check`
gate, are accepted with `--fragment=advanced`, and evaluate to something other
than the compiled Odin program. No production file was edited.

## Reproduce

```
mise exec -- bash tests/adversarial/advanced/run.sh
```

- Exit 1 while any defect below is present, 0 when all are fixed, 2 when the
  harness cannot measure.
- Last run: **15 pass, 11 defect, 0 broken, exit 1**.
  Complete log: `.raven/fable-advanced.n8wgo9rg/run.log` (each run prints its own path).
- One fixture: `mise exec -- bash tests/adversarial/advanced/run.sh f01_range_bound_frozen`
- `run.sh` is a one-line entry point; the harness is `run.py` (argument arrays,
  no shell). AGENTS.md asks for `.py` tests only, the stage brief names `run.sh`.

Method per fixture (`tests/adversarial/advanced/cases/<name>/`):

1. `odin check case.odin -file -no-entry-point -collection:raven=tests/parity_native
   -custom-attribute:raven_checked,raven_wrap` (the gate of `bin/raven-ir`).
2. `probe case.odin calls.txt`: the production `ir.load_path` (advanced) and
   `ir.call_proc_borrows`. The probe is built per run into the run directory and
   contains no fixture knowledge: values are built and printed from the IR types.
3. `ir.validate_module` is clean; `ir.module_to_json` parses as JSON and is
   identical on a second run.
4. Native build of `case.odin` + `native.odin` at `-o:none`; outputs are compared
   label by label. A `trap_*` label runs in its own process: a dead process is
   `FAULT` and the evaluator must fault too.

A finding passes once the frontend rejects the program or the evaluator agrees
with native Odin. `c_*` labels inside a finding are positive controls; if one
diverges the result is BROKEN, not DEFECT.

## Findings

| ID | Severity | Fixture | Defect |
|---|---|---|---|
| F1 | HIGH | `f01_range_bound_frozen` | range loop upper bound is frozen; Odin re-evaluates it every iteration |
| F2 | HIGH | `f02_assign_index_order` | `a[idx] = call(a[:])`: target index evaluated after the right-hand side |
| F3 | HIGH | `f03_compound_assign_order` | `a[i] op= call(a[:])`: old value read before the call, Odin reads it after |
| F4 | HIGH | `f04_struct_lit_order` | struct literal values evaluated in declaration order, Odin uses source order |
| F5 | HIGH | `f05_borrow_slice_write_lost` | a write through a slice of a scoped borrow is never written back |
| F6 | HIGH | `f06_call_result_into_borrowed` | `x = call(..)` on a borrowed `x` is overwritten by the borrow's write-back |
| F7 | HIGH | `f07_stale_fact_through_borrow` | `i != j` stays trusted after `i` changed through a borrow: aliasing pointers accepted |
| F8 | MEDIUM | `f08_aggregate_arg_snapshot` | aggregate argument copied after later arguments ran |
| F9 | MEDIUM | `f09_invariant_arg_fault` | trapping `spec.invariant` argument: native dies, default evaluator returns |
| F10 | LOW | `f10_measure_after_exit` | measure re-evaluated after the last iteration; spurious fault |
| F11 | LOW | `f11_invariant_exact` | checked invariants use exact integers, native runtime checks wrap |

F2, F3, F4 and F8 share a root: a pure procedure with a mutable slice parameter
and a result is an expression with a side effect, and the IR fixes an evaluation
order that is not Odin's. Rejecting such a call anywhere but as a whole
statement or the whole initialiser of a declaration would close all four.

### F1 (HIGH) range upper bound is frozen

`lower_range` (`ir/advanced.odin:527-534`) stores `hi` in `_hi` once. Odin
evaluates the upper bound before every iteration (measured, `-o:none`):

```odin
range_grow :: proc(n0: u32) -> u32 {
    n := n0
    c: u32 = 0
    for i in u32(0) ..< n {
        if n < 6 { n += 1 }
        c += 1
    }
    return c
}
```

`range_grow(2)`: native `6`, evaluator `2`. `range_shrink(6)` (`n -= 1` in the
body): native `3`, evaluator `6`. With `..< xs[0]` and a body that writes
`xs[0]`: native `ret=2 [2,0]`, evaluator `ret=4 [0,0]`. The derived measure
`_hi - i` and the "immutable trip count" argument rest on the frozen value, so
the termination claim is wrong too: the body can keep the native loop running
longer than the IR says. Constant bounds (`Static_Range`) are not affected.
Fix: reject a range whose upper bound reads anything the body can write (an
assigned local, the state, an element, a call), or re-evaluate it each iteration
and require an explicit measure.

### F2 (HIGH) assignment target index is evaluated after the value

`exec_stmt` for `Assign` (`ir/eval.odin:524-533`) evaluates `n.value`, then
`set_place` evaluates the index expressions. Odin computes the target address
first. `lower_tuple_assign` already freezes targets for `a, b = x, y`; the single
assignment does not.

```odin
bump :: proc(xs: []u32) -> u32 { old := xs[0]; xs[0] = old + 1; return old }
store_at :: proc(xs: []u32) { xs[xs[0]] = bump(xs) }
```

`[1,5,6,7]`: native `[2,1,6,7]`, evaluator `[2,5,1,7]`. Same through the state
(`s.arr[s.arr[0]] = bump(s.arr[:])`). Controls: constant index, and the parallel
form `xs[xs[0]], xs[3] = bump(xs), 9`, both agree.

### F3 (HIGH) compound assignment reads the place too early

`place op= rhs` is lowered to `place = place op rhs`, left operand first. Odin
evaluates `rhs`, then loads the place.

`xs[0] += bump(xs)` on `[1,..]`: native `xs[0] = 3` (2 + 1), evaluator `2`
(1 + 1). `s.arr[0] -= bump(s.arr[:])` on `10`: native `1`, evaluator `0`.
Controls: `xs[1] += bump(xs)` and the explicit `xs[0] = xs[0] + bump(xs)` agree.

### F4 (HIGH) struct literal evaluation order

`Struct_Lit` lists fields in declaration order and `eval_expr`
(`ir/eval.odin:298`) follows it. Odin evaluates in source order.

`Pt{b = bump(xs), a = xs[0]}` on `[1,5]`: native `{2,1}`, evaluator `{1,1}`.
`Pt{b = bump(xs), a = bump(xs)}`: native `a=2 b=1`, evaluator `a=1 b=2`.
Controls: declaration-order and positional literals agree.

### F5 (HIGH) slice write through a scoped borrow is lost

`check_borrows` sets `Borrow_Info.writes` from `bc.assigned`
(`ir/borrow.odin:1127-1131`); `write_stmt_cb` only sees `Assign`, call
destinations, borrow arguments and write-backs. A `Call_Stmt` or `Call` that
writes through a slice of the borrow's copy is not counted, so no
`Borrow_Writeback` is emitted.

```odin
whole :: proc(s: ^T) -> u32 {
    p := &s.arr
    fill(p^[:], 9)      // xs[0] = 9
    return s.arr[0]
}
```

Native `ret=9`, state `[9,2,3,4]`; evaluator `ret=1`, state unchanged. Also
through a field of the pointee (`p := &s.inner; fill(p.arr[:], 9)`), a row
(`p := &s.rows[1]`) and a call in an expression (`r := bump(p^[:])`).
Controls: an additional `p[3] = 1` makes the write-back appear; a pointer
parameter is always written back. Fix: a mutable-slice argument rooted at a
borrow local counts as a write (the same rule `analyze_loop` needs for
`state_locals`).

### F6 (HIGH) call result stored into a borrowed local

`collect_stmt_paths` (`ir/borrow.odin:571`, `:592`) lists the arguments of an
`Update_Call` / `Borrow_Call` but not `dest`. `x = call(...)` is therefore not
an access of `x`: a live borrow is neither ended nor reported.

```odin
update_dest :: proc(s: ^T) -> u32 {
    x: u32 = 1
    p := &x
    x = next(s)     // returns 7
    p^ += 1
    return x
}
```

Native `8`, evaluator `2`. Even when the borrow's last use is before the call
(`p^ += 1; x = next(s); return x`) the write-back lands after the call: native
`7`, evaluator `2`. Same with a borrowing callee (`x = inc(&y)`: native `51`,
evaluator `2`). Control `c_read_first` (a read of `x` between the borrow and
the call ends the borrow first) agrees. Fix: treat `dest` as a written place in
`collect_stmt_paths`.

### F7 (HIGH) stale disjointness fact: aliasing pointer arguments accepted

`bc.assigned` is computed before `process_block` inserts the
`Borrow_Writeback` statements (`ir/borrow.odin:1127` vs `:1150`). A local that
changes only through a scoped borrow counts as never assigned, so `stable_expr`
keeps trusting facts about it.

```odin
stale :: proc(a: ^[4]u32, i0, j: u32) {
    i := i0
    if i != j {
        q := &i
        q^ = j                      // i == j after the write-back
        add_both(&a[i], &a[j])      // p^ += 1; q^ += 10
    }
}
```

`stale(&[1,2,3,4], 0, 2)`: native `a[2] = 14`, evaluator `13` (two copies of
one element, the second write-back wins). The same with `i < j`. This is the
soundness requirement of `paths_disjoint` ("true only when disjoint on every
execution"), and every extractor that consumes the accepted `Borrow_Call`
inherits it. `r08_fact_assigned` shows the direct assignment `i = j` is
handled. Fix: mark the source root of every writing borrow as assigned before
the pass (or treat any local whose address is taken as unstable).

### F8 (MEDIUM) aggregate argument copied too late

`eval_expr` for `Call` (`ir/eval.odin:273-282`) keeps the argument values as
views of the caller's storage and `exec_proc` clones them only when the callee
starts. `check_expr_calls` (`ir/borrow.odin:761`) checks each call on its own,
so an aggregate argument next to a nested slice-writing call is accepted.

```odin
return first_small(s, bump8(s.a[:]))   // Small :: struct { a: [2]u8 }
```

Native `5` (the 2-byte struct is loaded when the argument is evaluated),
evaluator `6`. Same for an element `ss[1]`. For a 64-byte struct both sides
give `6` on darwin arm64 because the ABI passes it by reference (`c_big`):
agreement there is an accident of the ABI threshold, which argues for rejecting
both rather than cloning eagerly.

### F9 (MEDIUM) trapping invariant argument

`spec.invariant(e)` is a real call: Odin evaluates `e` every iteration, also
without `-define:RAVEN_RUNTIME_CHECKS`. `exec_loop` (`ir/eval.odin:713`) skips
invariants unless `check_invariants` is set.

`spec.invariant(100 / d > 0)` with `d = 0`, three iterations: native traps,
default evaluator `ret=3`. `spec.invariant(xs[i + 1] >= xs[i])`: native bounds
trap at the last iteration, evaluator `ret=3`. The default semantics (what an
extractor follows) report success for a program that dies. Fix: always evaluate
the invariant for its faults and only make the truth check optional, or reject
invariants with partial operations.

### F10 (LOW) measure evaluated once more than Odin

`exec_loop` evaluates `decreases` again after the post statements
(`ir/eval.odin:736-745`), also after the final iteration, in a state the loop
condition excludes. `spec.decreases((n - i) + 0 * (10 / (n - i)))`: native
`ret=3`, evaluator `Div_By_Zero`; `... + 0 * xs[i]`: evaluator `Index_OOB`.
Conservative (a spurious fault, never a wrong value), but it fails a
terminating, trap-free program. Fix: compare against the measure evaluated at
the top of the next iteration (after the condition).

### F11 (LOW) checked invariants are not what native checks

`eval_spec` (`ir/eval.odin:206`) evaluates invariants in exact integers;
`ir/eval.odin:59` says native Odin "does the same" with
`RAVEN_RUNTIME_CHECKS=true`. Native uses the wrapping arithmetic of the type.
`spec.invariant(a + 1 > a)`, `a: u8 = 255`: native panics, evaluator passes.
`spec.invariant(a - b > 0)`, `u32` `1 - 2`: native passes, evaluator
`Invariant_Violation`. Exact evaluation is right for measures; for invariants
either document the difference or evaluate them in program arithmetic.

## Controls

| ID | What it shows |
|---|---|
| P0 | the probe builds against the production `ir` package |
| C1 | 17 calls: nested arrays of structs, value copies, parallel assignment with frozen targets, hoisted compound index, `for cond` with break/continue, nested ranges with a non-constant bound the body does not write, `continue` inside a switch, early return from a range, slice of a slice, `u8` range up to 255, four bounds traps (negative and high index, `lo > hi`, `hi > len`) |
| C2 | 18 calls: scoped borrow with early return, break, continue, nesting, frozen index, early end before a parent access; `x := inc(&x)`; reborrow of a pointer parameter; borrow call as an `if` condition; `i < j` guarded swap; `a^[:mid]` / `a^[mid:]` split; recursion through a pointer with a measure; three traps |
| C3 | 9 calls: `Buf($T, $N)` at `u32`/4 and `i8`/2 with per-instance wrapping, generic `pick` at `u8` and `i16` with untyped bounds, `gcd`, mutual `is_even` / `is_odd` |
| R1–R3 | recursion without a measure is found through a pointer call, a generic instance, an `if` call condition and a loop condition (`E_RECURSION_NO_MEASURE`) |
| R4–R10 | fail-closed: generic from an untyped constant, slice local, update-call result into an indexed place, slicing a pointer without `^`, fact about an assigned local, slice write under a live borrow, by-value aggregate next to a pointer to it |
| R11–R12 | valid Odin rejected loudly rather than mis-lowered: `Pair(A__B, C)` vs `Pair(A, B__C)` (`E_MONO_COLLISION`), `$Elem` shadowing a package type (`E_DUPLICATE_DECL`) |

Every accepted fixture also passes `validate_module` and the JSON
parse-and-determinism check.

## Checked and not reported

- `#by_ptr` scalar next to a pointer to the same variable (`addp(&x, x)`,
  `upd(s, s.n)`): Odin passes a copy here; evaluator and native agree.
- `x = rev(x[:])` returning an array built from the slice: no result aliasing.
- Recursion detection through `Borrow_Call`, generic instances and conditions (R1–R3).
- Model-only faults (`Bound_Exceeded`, `Measure_*`, `Len_Overflow`, checked
  `Overflow`) where native Odin does not trap: documented semantics.
- Mangled-name collisions and polymorphic names shadowing package names are
  rejected, not confused (R11, R12). `[4]u8` vs a struct named `arr4_u8` likewise.

## Not covered

- The Quint and Lean emitters (not in this checkout), `extract-quint` failing
  closed on `06` and the two `neg_quint_*` cases.
- `For_Loop_Stmt.state_locals` / `mut_borrows` (only an extractor reads them).
  F5 suggests checking them for slice writes through a local array.
- Native results at `-o:speed` and on platforms other than darwin arm64 (F8's
  `c_big` label depends on the ABI).
- `@(raven_checked)` propagation into generic instances: native Odin never
  traps on overflow, so there is no native oracle.
- The stage 10–14 gates were not re-run: nothing under `ir/`, `bin/` or the
  existing tests changed.
