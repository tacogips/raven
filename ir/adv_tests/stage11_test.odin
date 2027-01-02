package adv_tests

// Stage 11 tests: loops with early exits, bounds, decreasing measures,
// invariants and well-founded recursion, on the native corpus packages 03-06
// (through core:odin/parser) plus the stage 11 corpus and inline sources.
// Every success case is paired with the negative case that makes the same
// check fire: the exact Fault_Kind, and for rejections the exact Diag_Code and
// position.
//
// Run with (see tests/adv_stage11.py):
//   odin test ir/adv_tests -collection:raven=tests/parity_native -collection:advc=tests/adv_corpus \
//        -custom-attribute:raven_checked,raven_wrap -define:RAVEN_RUNTIME_CHECKS=true

import ir ".."
import lp "advc:stage11/valid/loops"
import ls "raven:packages/03_loop_static_range"
import lw "raven:packages/04_loop_while_decreases"
import rb "raven:packages/05_recursion_bounded"
import ru "raven:packages/06_recursion_unbounded"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

CHECKED :: ir.Eval_Options{check_invariants = true}

call_chk :: proc(t: ^testing.T, m: ^ir.Module, name: string, state: ^ir.Value, args: ..ir.Value) -> (ir.Value, ir.Fault) {
    ret, f, ok := ir.call_proc_with(m, name, state, args, CHECKED, context.temp_allocator)
    testing.expectf(t, ok, "call of %s was refused", name)
    return ret, f
}

call_f :: proc(t: ^testing.T, m: ^ir.Module, name: string, args: ..ir.Value) -> (ir.Value, ir.Fault) {
    ret, f, ok := ir.call_proc(m, name, nil, args, context.temp_allocator)
    testing.expectf(t, ok, "call of %s was refused", name)
    return ret, f
}

arr8 :: proc(a: [8]u32) -> ir.Value {
    vals: [8]ir.Value
    for x, i in a {
        vals[i] = vi(x)
    }
    return varr(..vals[:])
}

source_line :: proc(rel: string, line: int) -> string {
    data, err := os.read_entire_file_from_path(strings.concatenate({ROOT, rel}, context.temp_allocator), context.temp_allocator)
    if err != nil {
        return ""
    }
    lines := strings.split_lines(string(data), context.temp_allocator)
    if line < 1 || line > len(lines) {
        return ""
    }
    return lines[line - 1]
}

top_loops :: proc(p: ir.Proc_Decl) -> []ir.For_Loop_Stmt {
    out := make([dynamic]ir.For_Loop_Stmt, context.temp_allocator)
    for s in p.body {
        if l, ok := s.node.(ir.For_Loop_Stmt); ok {
            append(&out, l)
        }
    }
    return out[:]
}

// ---------------------------------------------------------------- lowering of 03-06

@(test)
test_corpus_03_to_06_lower_with_the_expected_structure :: proc(t: ^testing.T) {
    m3 := load_adv(t, "tests/parity_native/packages/03_loop_static_range")
    defer ir.destroy_module(m3)
    m4 := load_adv(t, "tests/parity_native/packages/04_loop_while_decreases")
    defer ir.destroy_module(m4)
    m5 := load_adv(t, "tests/parity_native/packages/05_recursion_bounded")
    defer ir.destroy_module(m5)
    m6 := load_adv(t, "tests/parity_native/packages/06_recursion_unbounded")
    defer ir.destroy_module(m6)
    testing.expect_value(t, len(m3.procs), 3)
    testing.expect_value(t, len(m4.procs), 3)
    testing.expect_value(t, len(m5.procs), 3)
    testing.expect_value(t, len(m6.procs), 1)

    // 03: three static range loops with the exact trip count; no spec.bound needed
    for p in m3.procs {
        ls_ := top_loops(p)
        testing.expectf(t, len(ls_) == 1, "%s: expected one loop", p.name)
        if len(ls_) != 1 {
            continue
        }
        l := ls_[0]
        testing.expect_value(t, l.bound.kind, ir.Loop_Bound_Kind.Static_Range)
        testing.expect_value(t, l.bound.limit, 8)
        testing.expect(t, l.decreases != nil, "a range loop derives its measure")
        testing.expect_value(t, len(l.post), 1)
    }
    testing.expect_value(t, len(ir.find_bound_gaps(m3, context.temp_allocator)), 0)
    sum_until := ir.find_proc(m3, "sum_until")
    l := top_loops(sum_until^)[0]
    testing.expect(t, l.has_break, "sum_until breaks")
    testing.expect(t, !l.has_return, "sum_until has no return in the loop")
    testing.expect_value(t, len(l.invariants), 1)
    first_gt := ir.find_proc(m3, "first_gt")
    l = top_loops(first_gt^)[0]
    testing.expect(t, l.has_return && !l.has_break, "first_gt returns from inside the loop")
    // explicit functional state: the accumulator and the index, sorted
    names := make([dynamic]string, context.temp_allocator)
    for id in top_loops(sum_until^)[0].state_locals {
        append(&names, sum_until.locals[id].name)
    }
    testing.expect_value(t, len(names), 2)
    testing.expect(t, slice.contains(names[:], "acc") && slice.contains(names[:], "i"), "state locals are acc and i")

    // 04: explicit bounds 10, 2, 8; measures present; no gap
    bounds := make([dynamic]u64, context.temp_allocator)
    for p in m4.procs {
        for l4 in top_loops(p) {
            testing.expect_value(t, l4.bound.kind, ir.Loop_Bound_Kind.Explicit_Bound)
            testing.expect(t, l4.decreases != nil, "measure")
            append(&bounds, l4.bound.limit)
        }
    }
    testing.expect(t, slice.equal(bounds[:], []u64{10, 2, 8}), "loop bounds")
    testing.expect_value(t, len(ir.find_bound_gaps(m4, context.temp_allocator)), 0)

    // 05: gcd is self recursive (scc 0), is_even/is_odd share one group; bounds 32 / 16 / 16
    gcd := ir.find_proc(m5, "gcd_u32")
    ev := ir.find_proc(m5, "is_even_u16")
    od := ir.find_proc(m5, "is_odd_u16")
    testing.expect(t, gcd.is_recursive && ev.is_recursive && od.is_recursive, "all recursive")
    testing.expect(t, ev.scc_id == od.scc_id && ev.scc_id != gcd.scc_id, "mutual group")
    testing.expect_value(t, gcd.rec_bound.limit, 32)
    testing.expect_value(t, ev.rec_bound.limit, 16)
    testing.expect_value(t, od.rec_bound.limit, 16)
    testing.expect(t, gcd.decreases != nil && ev.decreases != nil && od.decreases != nil, "measures")
    testing.expect_value(t, len(ir.find_bound_gaps(m5, context.temp_allocator)), 0)

    // 06: recursive with a measure and NO bound: the one gap a bounded backend must refuse
    gaps := ir.find_bound_gaps(m6, context.temp_allocator)
    testing.expect_value(t, len(gaps), 1)
    if len(gaps) == 1 {
        testing.expect_value(t, gaps[0].proc_name, "gcd_unbounded")
        testing.expect(t, !gaps[0].is_loop, "a recursion gap")
    }
    testing.expect_value(t, ir.find_proc(m6, "gcd_unbounded").rec_bound.kind, ir.Loop_Bound_Kind.None)

    // the core fragment still rejects loops and recursion exactly where it did
    for pkg in ([?]string{"03_loop_static_range", "05_recursion_bounded"}) {
        core := ir.load_path(strings.concatenate({ROOT, "tests/parity_native/packages/", pkg}, context.temp_allocator))
        defer ir.destroy_module(core)
        testing.expect(t, len(core.diags) > 0, "core fragment must reject")
    }
}

// ---------------------------------------------------------------- 03_loop_static_range

@(test)
test_corpus_03_documented_and_differential :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/03_loop_static_range")
    defer ir.destroy_module(m)
    a := [8]u32{3, 0, 9, 4, 0, 12, 1, 7}
    maxes := [8]u32{max(u32), max(u32), max(u32), max(u32), max(u32), max(u32), max(u32), max(u32)}
    for th in ([?]u32{0, 3, 8, 12, max(u32)}) {
        v, f := call_chk(t, m, "count_above", nil, arr8(a), vi(th))
        expect_fault(t, f.kind, .None, "count_above")
        testing.expect_value(t, v.i, i128(ls.count_above(a, th)))
        v, f = call_chk(t, m, "first_gt", nil, arr8(a), vi(th))
        expect_fault(t, f.kind, .None, "first_gt")
        testing.expect_value(t, v.i, i128(ls.first_gt(a, th)))
    }
    v, f := call_chk(t, m, "count_above", nil, arr8(maxes), vi(0))
    testing.expect_value(t, v.i, 8)
    v, f = call_chk(t, m, "first_gt", nil, arr8({}), vi(0))
    testing.expect_value(t, v.i, 8) // absent: N
    v, f = call_chk(t, m, "sum_until", nil, arr8(maxes), vi(5))
    expect_fault(t, f.kind, .None, "sum_until max")
    testing.expect_value(t, v.i, 8 * i128(max(u32))) // the u64 accumulator holds it, invariant included
    v, f = call_chk(t, m, "sum_until", nil, arr8(a), vi(0)) // stop at the first zero: only a[0]
    testing.expect_value(t, v.i, 3)

    r := Rng{0x1234_5678_9abc_def1}
    for n in 0 ..< 3000 {
        arr: [8]u32
        for i in 0 ..< 8 {
            switch next(&r) % 5 {
            case 0: arr[i] = 0
            case 1: arr[i] = u32(next(&r) % 6)
            case 2: arr[i] = max(u32) - u32(next(&r) % 3)
            case: arr[i] = u32(next(&r))
            }
        }
        th := arr[next(&r) % 8] if n % 2 == 0 else u32(next(&r) % 8)
        stop := arr[next(&r) % 8] if n % 3 != 0 else u32(next(&r))
        va := arr8(arr)
        v, f = call_chk(t, m, "count_above", nil, va, vi(th))
        if f.kind != .None || v.i != i128(ls.count_above(arr, th)) {
            testing.expectf(t, false, "count_above %v %v: fault %v value %v", arr, th, f.kind, v.i)
            return
        }
        v, f = call_chk(t, m, "first_gt", nil, va, vi(th))
        if f.kind != .None || v.i != i128(ls.first_gt(arr, th)) {
            testing.expectf(t, false, "first_gt %v %v: fault %v value %v", arr, th, f.kind, v.i)
            return
        }
        v, f = call_chk(t, m, "sum_until", nil, va, vi(stop))
        if f.kind != .None || v.i != i128(ls.sum_until(arr, stop)) {
            testing.expectf(t, false, "sum_until %v %v: fault %v value %v", arr, stop, f.kind, v.i)
            return
        }
    }
}

@(test)
test_corpus_03_mutated_invariant_is_caught :: proc(t: ^testing.T) {
    // The invariant of count_above is `count <= i`; the mutant `count < i` is
    // false on the very first iteration. It is only noticed when checking is on.
    data, err := os.read_entire_file_from_path(strings.concatenate({ROOT, "tests/parity_native/packages/03_loop_static_range/loop_static_range.odin"}, context.temp_allocator), context.temp_allocator)
    testing.expect(t, err == nil, "read corpus 03")
    src, replaced := strings.replace(string(data), "spec.invariant(count <= i)", "spec.invariant(count < i)", 1, context.temp_allocator)
    testing.expect(t, replaced, "mutation applies")
    m := load_src(t, src)
    defer ir.destroy_module(m)
    a := arr8({3, 0, 9, 4, 0, 12, 1, 7})
    v, f := call_f(t, m, "count_above", a, vi(0))
    expect_fault(t, f.kind, .None, "unchecked run ignores the invariant")
    testing.expect_value(t, v.i, 6)
    _, f = call_chk(t, m, "count_above", nil, a, vi(0))
    expect_fault(t, f.kind, .Invariant_Violation, "checked run")
    testing.expect_value(t, f.span.start_line, 14)
    testing.expect(t, strings.contains(source_line("tests/parity_native/packages/03_loop_static_range/loop_static_range.odin", f.span.start_line), "spec.invariant"), "fault points at the invariant")

    // a mutated break condition changes the result (the IR is not insensitive to early exits)
    src2, ok2 := strings.replace(string(data), "if arr[i] == stop {\n            break", "if arr[i] == stop + 1 {\n            break", 1, context.temp_allocator)
    testing.expect(t, ok2, "second mutation applies")
    m2 := load_src(t, src2)
    defer ir.destroy_module(m2)
    arr := [8]u32{3, 0, 9, 4, 0, 12, 1, 7}
    v, _ = call_f(t, m2, "sum_until", arr8(arr), vi(9))
    base, _ := call_f(t, m, "sum_until", arr8(arr), vi(9))
    testing.expect(t, v.i != base.i, "break mutant must change sum_until")
    testing.expect_value(t, base.i, i128(ls.sum_until(arr, 9)))
}

// ---------------------------------------------------------------- 04_loop_while_decreases

bsearch_trips :: proc(arr: [8]u32, target: u32) -> int {
    lo, hi := 0, 8
    trips := 0
    for lo < hi {
        trips += 1
        mid := lo + (hi - lo) / 2
        if arr[mid] == target {
            return trips
        }
        if arr[mid] < target {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return trips
}

@(test)
test_corpus_04_success_and_loop_faults :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/04_loop_while_decreases")
    defer ir.destroy_module(m)
    a := [8]u32{1, 3, 5, 7, 9, 11, 13, 15}
    for tgt in ([?]u32{1, 3, 5, 7, 9, 11, 13, 15, 0, 4, 16}) {
        v, f := call_chk(t, m, "bsearch_u32", nil, arr8(a), vi(tgt))
        expect_fault(t, f.kind, .None, "bsearch")
        testing.expect_value(t, v.i, i128(lw.bsearch_u32(a, tgt)))
    }
    // tight bound 2: found within two trips, absent needs four
    v, f := call_chk(t, m, "bsearch_tight_bound", nil, arr8(a), vi(9))
    expect_fault(t, f.kind, .None, "tight hit")
    testing.expect_value(t, v.i, 4)
    v, f = call_chk(t, m, "bsearch_tight_bound", nil, arr8(a), vi(5))
    expect_fault(t, f.kind, .None, "tight hit 2")
    testing.expect_value(t, v.i, 2)
    _, f = call_chk(t, m, "bsearch_tight_bound", nil, arr8(a), vi(0))
    expect_fault(t, f.kind, .Bound_Exceeded, "absent target needs 4 trips")
    testing.expect(t, strings.contains(source_line("tests/parity_native/packages/04_loop_while_decreases/loop_while_decreases.odin", f.span.start_line), "for lo < hi"),
        "Bound_Exceeded points at the loop")

    // strided_sum: exact measure `8 - i` keeps working after i left [0, 8]
    for s in ([?]u32{1, 2, 3, 7, 8, 100, max(u32)}) {
        v, f = call_chk(t, m, "strided_sum", nil, arr8(a), vi(s))
        expect_fault(t, f.kind, .None, "strided_sum")
        testing.expect_value(t, v.i, i128(lw.strided_sum(a, s)))
    }
    // step 0: the measure does not decrease (native would loop forever)
    _, f = call_chk(t, m, "strided_sum", nil, arr8(a), vi(0))
    expect_fault(t, f.kind, .Measure_Not_Decreasing, "step 0")
    testing.expect(t, strings.contains(source_line("tests/parity_native/packages/04_loop_while_decreases/loop_while_decreases.odin", f.span.start_line), "for i < 8"),
        "Measure_Not_Decreasing points at the loop")
}

@(test)
test_corpus_04_differential :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/04_loop_while_decreases")
    defer ir.destroy_module(m)
    r := Rng{0xfeed_beef_1234_5678}
    for n in 0 ..< 3000 {
        arr: [8]u32
        x := u32(next(&r) % 4)
        for i in 0 ..< 8 {
            x += u32(next(&r) % 4) // non-decreasing, duplicates allowed
            arr[i] = x
        }
        tgt := arr[next(&r) % 8] if n % 2 == 0 else u32(next(&r) % 40)
        v, f := call_chk(t, m, "bsearch_u32", nil, arr8(arr), vi(tgt))
        if f.kind != .None || v.i != i128(lw.bsearch_u32(arr, tgt)) {
            testing.expectf(t, false, "bsearch_u32 %v %v: fault %v value %v", arr, tgt, f.kind, v.i)
            return
        }
        // the tight-bound variant: Bound_Exceeded exactly when the search needs more than 2 trips
        trips := bsearch_trips(arr, tgt)
        v, f = call_chk(t, m, "bsearch_tight_bound", nil, arr8(arr), vi(tgt))
        if trips > 2 {
            if f.kind != .Bound_Exceeded {
                testing.expectf(t, false, "tight %v %v: %d trips but fault %v", arr, tgt, trips, f.kind)
                return
            }
        } else if f.kind != .None || v.i != i128(lw.bsearch_tight_bound(arr, tgt)) {
            testing.expectf(t, false, "tight %v %v: fault %v value %v", arr, tgt, f.kind, v.i)
            return
        }
        step := u32(next(&r) % 12) + 1
        v, f = call_chk(t, m, "strided_sum", nil, arr8(arr), vi(step))
        if f.kind != .None || v.i != i128(lw.strided_sum(arr, step)) {
            testing.expectf(t, false, "strided_sum %v %v: fault %v value %v", arr, step, f.kind, v.i)
            return
        }
    }
}

// A mutant is a copy of a native corpus source with one edit. The evaluator must
// notice every edit: the faults below are exactly the ones the original avoids.
mutate :: proc(t: ^testing.T, rel, from, to: string, count := 1) -> ^ir.Module {
    data, err := os.read_entire_file_from_path(strings.concatenate({ROOT, rel}, context.temp_allocator), context.temp_allocator)
    testing.expect(t, err == nil, "read corpus source")
    src, replaced := strings.replace(string(data), from, to, count, context.temp_allocator)
    testing.expectf(t, replaced, "mutation %q must apply", from)
    return load_src(t, src)
}

@(test)
test_corpus_mutants_04_to_06_are_detected :: proc(t: ^testing.T) {
    P4 :: "tests/parity_native/packages/04_loop_while_decreases/loop_while_decreases.odin"
    P5 :: "tests/parity_native/packages/05_recursion_bounded/recursion_bounded.odin"
    P6 :: "tests/parity_native/packages/06_recursion_unbounded/recursion_unbounded.odin"
    a := arr8({1, 3, 5, 7, 9, 11, 13, 15})

    // `lo = mid + 1` -> `lo = mid`: the interval stops shrinking
    m := mutate(t, P4, "lo = mid + 1", "lo = mid")
    _, f := call_f(t, m, "bsearch_u32", a, vi(16))
    expect_fault(t, f.kind, .Measure_Not_Decreasing, "lo = mid")
    ir.destroy_module(m)

    // the loop bound 2 -> 4: an absent target now fits, which the original reports as Bound_Exceeded
    m = mutate(t, P4, "spec.bound(2)", "spec.bound(4)")
    v, f2 := call_f(t, m, "bsearch_tight_bound", a, vi(0))
    expect_fault(t, f2.kind, .None, "bound 4 admits 4 trips")
    testing.expect_value(t, v.i, 8)
    ir.destroy_module(m)
    // ... and 2 -> 1 breaks a hit that needs two trips
    m = mutate(t, P4, "spec.bound(2)", "spec.bound(1)")
    _, f2 = call_f(t, m, "bsearch_tight_bound", a, vi(5))
    expect_fault(t, f2.kind, .Bound_Exceeded, "bound 1")
    ir.destroy_module(m)

    // a measure that grows instead of shrinking: `8 - i` -> `i`
    m = mutate(t, P4, "spec.decreases(8 - i)", "spec.decreases(i)")
    _, f2 = call_f(t, m, "strided_sum", a, vi(1))
    expect_fault(t, f2.kind, .Measure_Not_Decreasing, "measure i grows")
    ir.destroy_module(m)
    // a measure that is already below zero while the loop continues: `8 - i` -> `0 - i - 1`
    m = mutate(t, P4, "spec.decreases(8 - i)", "spec.decreases(0 - i - 1)")
    _, f2 = call_f(t, m, "strided_sum", a, vi(1))
    expect_fault(t, f2.kind, .Measure_Negative, "negative measure")
    ir.destroy_module(m)

    // recursion: bound(16) -> bound(15) breaks is_even(16)
    // (changing only one member of the mutual group is rejected: the group shares one bound)
    data5, _ := os.read_entire_file_from_path(strings.concatenate({ROOT, P5}, context.temp_allocator), context.temp_allocator)
    one_sided, _ := strings.replace(string(data5), "spec.bound(16)", "spec.bound(15)", 1, context.temp_allocator)
    split := ir.load_source("t.odin", one_sided, ADV)
    testing.expect(t, len(split.diags) == 1 && split.diags[0].code == .E_SPEC_INVALID, "group bounds must agree")
    ir.destroy_module(split)
    m = mutate(t, P5, "spec.bound(16)", "spec.bound(15)", -1)
    _, f2 = call_f(t, m, "is_even_u16", vi(16))
    expect_fault(t, f2.kind, .Bound_Exceeded, "bound 15")
    v, f2 = call_f(t, m, "is_even_u16", vi(15))
    expect_fault(t, f2.kind, .None, "15 calls still fit")
    ir.destroy_module(m)

    // the recursive call forgets to shrink the measure
    m = mutate(t, P6, "return gcd_unbounded(b, a % b)", "return gcd_unbounded(a, b)")
    _, f2 = call_f(t, m, "gcd_unbounded", vi(48), vi(18))
    expect_fault(t, f2.kind, .Measure_Not_Decreasing, "gcd(a, b)")
    ir.destroy_module(m)

    // dropping the measure of a recursive procedure is a static error, with the right code
    data, _ := os.read_entire_file_from_path(strings.concatenate({ROOT, P6}, context.temp_allocator), context.temp_allocator)
    src, _ := strings.replace(string(data), "spec.decreases(b)", "", 1, context.temp_allocator)
    bad := ir.load_source("t.odin", src, ADV)
    defer ir.destroy_module(bad)
    testing.expect(t, len(bad.diags) == 1 && bad.diags[0].code == .E_RECURSION_NO_MEASURE, "missing measure is E_RECURSION_NO_MEASURE")
}

// ---------------------------------------------------------------- 05 / 06 recursion

gcd_calls :: proc(a, b: u64) -> int {
    n := 0
    a, b := a, b
    for b != 0 {
        a, b = b, a % b
        n += 1
    }
    return n
}

@(test)
test_corpus_05_gcd_and_bound :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/05_recursion_bounded")
    defer ir.destroy_module(m)
    // documented: (832040, 514229) is the deepest pair that fits bound(32); (1836311903, 1134903170) is not
    v, f := call_f(t, m, "gcd_u32", vi(832040), vi(514229))
    expect_fault(t, f.kind, .None, "fib pair within the bound")
    testing.expect_value(t, v.i, 1)
    testing.expect(t, gcd_calls(832040, 514229) <= 32, "model: at most 32 recursive calls")
    _, f = call_f(t, m, "gcd_u32", vi(1836311903), vi(1134903170))
    expect_fault(t, f.kind, .Bound_Exceeded, "fib pair beyond the bound")
    testing.expect(t, gcd_calls(1836311903, 1134903170) > 32, "model: more than 32 recursive calls")
    line := source_line("tests/parity_native/packages/05_recursion_bounded/recursion_bounded.odin", f.span.start_line)
    testing.expectf(t, strings.contains(line, "gcd_u32(b, a % b)"), "the fault is located at the recursive call, not %q", line)

    // an exact bound: the longest chain that still fits, then one more call
    v, f = call_f(t, m, "gcd_u32", vi(48), vi(18))
    testing.expect_value(t, v.i, 6)
    pairs := [?][2]u32{{48, 18}, {18, 48}, {0, 0}, {7, 0}, {0, 9}, {17, 5}, {832040, 514229}, {max(u32), max(u32) - 1}}
    for pr in pairs {
        v, f = call_f(t, m, "gcd_u32", vi(pr[0]), vi(pr[1]))
        steps := gcd_calls(u64(pr[0]), u64(pr[1]))
        if steps > 32 {
            expect_fault(t, f.kind, .Bound_Exceeded, "deep pair")
        } else {
            expect_fault(t, f.kind, .None, "gcd")
            testing.expect_value(t, v.i, i128(rb.gcd_u32(pr[0], pr[1])))
        }
    }
    // Fibonacci pairs: the model decides, the native result must agree when no fault
    fa_, fb_ := u64(1), u64(1)
    for _ in 0 ..< 44 {
        fa_, fb_ = fa_ + fb_, fa_
        if fa_ > u64(max(u32)) {
            break
        }
        v, f = call_f(t, m, "gcd_u32", vi(fa_), vi(fb_))
        if gcd_calls(fa_, fb_) > 32 {
            expect_fault(t, f.kind, .Bound_Exceeded, "fib")
        } else {
            expect_fault(t, f.kind, .None, "fib")
            testing.expect_value(t, v.i, i128(rb.gcd_u32(u32(fa_), u32(fb_))))
        }
    }
}

@(test)
test_corpus_05_mutual_recursion :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/05_recursion_bounded")
    defer ir.destroy_module(m)
    for n in ([?]u16{0, 1, 2, 7, 10, 15, 16}) {
        e, f := call_f(t, m, "is_even_u16", vi(n))
        expect_fault(t, f.kind, .None, "is_even")
        testing.expect_value(t, e.i, i128(rb.is_even_u16(n) ? 1 : 0))
        o, _ := call_f(t, m, "is_odd_u16", vi(n))
        testing.expect_value(t, o.i, i128(rb.is_odd_u16(n) ? 1 : 0))
        testing.expect(t, e.i != o.i, "exactly one of even / odd")
    }
    // 17 nested calls exceed the shared bound of 16, from either entry point
    for n in ([?]u16{17, 20, 1000}) {
        _, f := call_f(t, m, "is_even_u16", vi(n))
        expect_fault(t, f.kind, .Bound_Exceeded, "is_even beyond the bound")
        _, f = call_f(t, m, "is_odd_u16", vi(n))
        expect_fault(t, f.kind, .Bound_Exceeded, "is_odd beyond the bound")
    }
    // the group shares one depth: is_even(16) uses all 16 calls going through is_odd and back
    v, f := call_f(t, m, "is_even_u16", vi(16))
    expect_fault(t, f.kind, .None, "is_even 16")
    testing.expect_value(t, v.i, 1)
}

@(test)
test_corpus_06_unbounded_gcd_is_total :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/06_recursion_unbounded")
    defer ir.destroy_module(m)
    pairs := [?][2]u32{{48, 18}, {0, 0}, {7, 0}, {2971215073, 1836311903}, {max(u32), max(u32) - 1}, {4294967295, 1}, {1000000007, 998244353}}
    for pr in pairs {
        v, f := call_f(t, m, "gcd_unbounded", vi(pr[0]), vi(pr[1]))
        expect_fault(t, f.kind, .None, "gcd_unbounded is total")
        testing.expect_value(t, v.i, i128(ru.gcd_unbounded(pr[0], pr[1])))
    }
    r := Rng{0x0123_4567_89ab_cdef}
    for _ in 0 ..< 3000 {
        a, b := u32(next(&r)), u32(next(&r))
        if next(&r) % 4 == 0 {
            b = u32(next(&r) % 100)
        }
        v, f := call_f(t, m, "gcd_unbounded", vi(a), vi(b))
        if f.kind != .None || v.i != i128(ru.gcd_unbounded(a, b)) {
            testing.expectf(t, false, "gcd_unbounded %v %v: fault %v value %v", a, b, f.kind, v.i)
            return
        }
    }
    // Fibonacci worst case: more than 32 calls, which the bounded variant cannot do
    v, f := call_f(t, m, "gcd_unbounded", vi(1836311903), vi(1134903170))
    expect_fault(t, f.kind, .None, "deep chain")
    testing.expect_value(t, v.i, 1)
    testing.expect(t, gcd_calls(1836311903, 1134903170) > 32, "the chain really is deeper than 32")
}

// ---------------------------------------------------------------- stage 11 corpus (nested, state, slices)

acc_val :: proc(total: u32, h: [4]u8) -> ir.Value {
    return vstruct(vi(total), varr(vi(h[0]), vi(h[1]), vi(h[2]), vi(h[3])))
}

@(test)
test_stage11_corpus_matches_native :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/adv_corpus/stage11/valid/loops")
    defer ir.destroy_module(m)
    r := Rng{0x5555_aaaa_1357_9bdf}
    for _ in 0 ..< 1500 {
        mat: [3][3]u32
        for i in 0 ..< 3 {
            for j in 0 ..< 3 {
                mat[i][j] = u32(next(&r) % 8)
            }
        }
        rows: [3]ir.Value
        for i in 0 ..< 3 {
            rows[i] = varr(vi(mat[i][0]), vi(mat[i][1]), vi(mat[i][2]))
        }
        want := u32(next(&r) % 9)
        v, f := call_chk(t, m, "nested_find", nil, varr(..rows[:]), vi(want))
        if f.kind != .None || v.i != i128(lp.nested_find(mat, want)) {
            testing.expectf(t, false, "nested_find %v %v: fault %v value %v", mat, want, f.kind, v.i)
            return
        }
    }
    for n in ([?]u32{0, 1, 2, 5, 9, 16}) {
        v, f := call_f(t, m, "sum_odd", vi(n))
        expect_fault(t, f.kind, .None, "sum_odd")
        testing.expect_value(t, v.i, i128(lp.sum_odd(n)))
        v, f = call_f(t, m, "sum_odd_capped", vi(n))
        expect_fault(t, f.kind, .None, "sum_odd_capped within 16 trips")
        testing.expect_value(t, v.i, i128(lp.sum_odd_capped(n)))
        v, f = call_f(t, m, "count_skip", vi(n))
        expect_fault(t, f.kind, .None, "count_skip")
        testing.expect_value(t, v.i, i128(lp.count_skip(n)))
    }
    // 17 trips with bound(16): Bound_Exceeded, while the unbounded variant is fine
    _, f := call_f(t, m, "sum_odd_capped", vi(17))
    expect_fault(t, f.kind, .Bound_Exceeded, "17 trips")
    v, f2 := call_f(t, m, "sum_odd", vi(17))
    expect_fault(t, f2.kind, .None, "sum_odd 17")
    testing.expect_value(t, v.i, 64)

    // write-back through the slice in a loop, including n beyond len
    for n in ([?]u32{0, 2, 4, 6}) {
        native := [4]u32{9, 9, 9, 9}
        lp.fill_prefix(native[:], n, 100)
        owner := varr(vi(9), vi(9), vi(9), vi(9))
        slc := ir.value_slice(owner.elems)
        _, f = call_chk(t, m, "fill_prefix", nil, slc, vi(n), vi(100))
        expect_fault(t, f.kind, .None, "fill_prefix")
        for i in 0 ..< 4 {
            testing.expect_value(t, owner.elems[i].i, i128(native[i]))
        }
    }

    // state updates: a loop with break, early return, and a recursive state update
    acc := lp.Acc{}
    st := acc_val(0, {})
    for k in ([?]u32{1, 2, 3, 4, 5}) {
        v, f = call_chk(t, m, "acc_add_run", &st, vi(k))
        expect_fault(t, f.kind, .None, "acc_add_run")
        nat := lp.acc_add_run(&acc, k)
        testing.expect_value(t, v.i, i128(nat ? 1 : 0))
        testing.expect(t, ir.values_equal(st, acc_val(acc.total, acc.hist)), "state differs from native")
    }
    // hist[0] == 255 returns false before touching anything
    st = acc_val(7, {255, 0, 0, 0})
    before := ir.clone_value(st, context.temp_allocator)
    v, f = call_chk(t, m, "acc_add_run", &st, vi(1))
    expect_fault(t, f.kind, .None, "early return")
    testing.expect_value(t, v.i, 0)
    testing.expect(t, ir.values_equal(st, before), "early return leaves the state alone")
    // a fault mid-loop (u32 total overflow) rolls the whole call back
    st = acc_val(max(u32) - 1, {1, 0, 0, 0})
    before = ir.clone_value(st, context.temp_allocator)
    _, f = call_chk(t, m, "acc_add_run", &st, vi(5))
    expect_fault(t, f.kind, .Overflow, "total overflows inside the loop")
    testing.expect(t, ir.values_equal(st, before), "faulting loop must not commit the state")

    st = acc_val(0, {})
    _, f = call_chk(t, m, "tally", &st, vi(6))
    expect_fault(t, f.kind, .None, "tally 6 is within bound(6)")
    testing.expect_value(t, st.fields[0].i, 6)
    st = acc_val(0, {})
    _, f = call_chk(t, m, "tally", &st, vi(7))
    expect_fault(t, f.kind, .Bound_Exceeded, "tally 7")
    testing.expect_value(t, st.fields[0].i, 0) // atomic: nothing of the 6 successful steps is visible

    xs := [4]u32{1, 20, 300, 4000}
    v, f = call_f(t, m, "sum_from", varr(vi(1), vi(20), vi(300), vi(4000)), vi(0))
    expect_fault(t, f.kind, .None, "sum_from")
    testing.expect_value(t, v.i, i128(lp.sum_from(xs, 0)))
    v, f = call_f(t, m, "sum_from", varr(vi(1), vi(20), vi(300), vi(4000)), vi(4))
    testing.expect_value(t, v.i, 0)
    // i = 9: the measure 4 - 9 is negative in exact arithmetic (no wrap, no Overflow)
    _, f = call_f(t, m, "sum_from", varr(vi(1), vi(20), vi(300), vi(4000)), vi(9))
    expect_fault(t, f.kind, .Measure_Negative, "sum_from entry beyond 4")
}

// ---------------------------------------------------------------- loop semantics on inline sources

SEM_SRC :: `package t
import "raven:spec"

// continue skips the rest of the body, but the post step and the measure check still run
stuck_continue :: proc(n: u32) -> u32 {
    k: u32 = 0
    for k < n {
        spec.decreases(n - k)
        if true {
            continue
        }
        k += 1
    }
    return k
}

// break skips the measure check entirely
break_first :: proc(n: u32) -> u32 {
    k: u32 = 0
    for k < n {
        spec.decreases(n - k)
        break
    }
    return k
}

// break leaves the inner loop only; the outer index keeps counting
inner_break :: proc() -> u32 {
    total: u32 = 0
    for i in u32(0) ..< 3 {
        for j in u32(0) ..< 5 {
            if j == 2 {
                break
            }
            total += 1
        }
        total += 10
    }
    return total
}

early_return :: proc(n: u32) -> u32 {
    for i in u32(0) ..< n {
        for j in u32(0) ..< n {
            if i * n + j == 7 {
                return i * 100 + j
            }
        }
    }
    return 9999
}

neg_measure :: proc(n: u32) -> u32 {
    i: u32 = 0
    for i < 10 {
        spec.decreases(4 - i)
        i += 1
    }
    return i
}

signed_down :: proc(n: i32) -> i32 {
    k := n
    for k != 0 {
        spec.decreases(k)
        k -= 1
    }
    return k
}

capped :: proc(n: u32) -> u32 {
    k: u32 = 0
    for k < n {
        spec.decreases(n - k)
        spec.bound(3)
        k += 1
    }
    return k
}

bad_invariant :: proc(n: u32) -> u32 {
    k: u32 = 0
    for k < n {
        spec.invariant(k < 2)
        spec.decreases(n - k)
        k += 1
    }
    return k
}

zero_trip :: proc() -> u32 {
    k: u32 = 0
    for i in u32(5) ..< 5 {
        k += 1
    }
    for i in u32(7) ..< 3 {
        k += 1
    }
    return k
}

// a recursion whose measure does not decrease
loop_forever :: proc(n: u32) -> u32 {
    spec.decreases(n)
    if n == 100 {
        return 0
    }
    return loop_forever(n)
}

// the measure of the callee argument is negative
down_signed :: proc(n: i32) -> i32 {
    spec.decreases(n)
    if n == 0 {
        return 0
    }
    return down_signed(n - 1)
}

// mutual recursion whose second member does not decrease
ping :: proc(n: u32) -> u32 {
    spec.decreases(n)
    spec.bound(8)
    if n == 0 {
        return 0
    }
    return pong(n)
}

pong :: proc(n: u32) -> u32 {
    spec.decreases(n)
    spec.bound(8)
    return ping(n - 1)
}
`

@(test)
test_loop_semantics_success_and_fault_pairs :: proc(t: ^testing.T) {
    m := load_src(t, SEM_SRC)
    defer ir.destroy_module(m)

    // continue: the body's `k += 1` is skipped, so the measure never decreases
    _, f := call_chk(t, m, "stuck_continue", nil, vi(3))
    expect_fault(t, f.kind, .Measure_Not_Decreasing, "continue still checks the measure")
    v: ir.Value
    v, f = call_chk(t, m, "stuck_continue", nil, vi(0))
    expect_fault(t, f.kind, .None, "no iteration, no check")

    // break: no measure check
    v, f = call_chk(t, m, "break_first", nil, vi(3))
    expect_fault(t, f.kind, .None, "break")
    testing.expect_value(t, v.i, 0)

    v, f = call_chk(t, m, "inner_break", nil)
    expect_fault(t, f.kind, .None, "inner_break")
    testing.expect_value(t, v.i, 3 * (2 + 10))

    v, f = call_chk(t, m, "early_return", nil, vi(4))
    expect_fault(t, f.kind, .None, "early return from nested loops")
    testing.expect_value(t, v.i, 103)
    v, f = call_chk(t, m, "early_return", nil, vi(2))
    testing.expect_value(t, v.i, 9999)

    // the unsigned measure `4 - i` goes negative once i > 4 while the loop goes on
    _, f = call_chk(t, m, "neg_measure", nil, vi(0))
    expect_fault(t, f.kind, .Measure_Negative, "unsigned measure beyond zero")

    // signed measures: count down from a positive start is fine, from a negative one is not
    v, f = call_chk(t, m, "signed_down", nil, vi(5))
    expect_fault(t, f.kind, .None, "signed_down 5")
    testing.expect_value(t, v.i, 0)
    _, f = call_chk(t, m, "signed_down", nil, vi(-1))
    expect_fault(t, f.kind, .Measure_Negative, "signed_down -1")

    v, f = call_chk(t, m, "capped", nil, vi(3))
    expect_fault(t, f.kind, .None, "capped at the bound")
    testing.expect_value(t, v.i, 3)
    _, f = call_chk(t, m, "capped", nil, vi(4))
    expect_fault(t, f.kind, .Bound_Exceeded, "capped one past the bound")

    // invariants: noticed only on request, at the iteration that breaks them
    v, f = call_f(t, m, "bad_invariant", vi(5))
    expect_fault(t, f.kind, .None, "invariants are not evaluated by default")
    testing.expect_value(t, v.i, 5)
    _, f = call_chk(t, m, "bad_invariant", nil, vi(5))
    expect_fault(t, f.kind, .Invariant_Violation, "k reaches 2")
    v, f = call_chk(t, m, "bad_invariant", nil, vi(2))
    expect_fault(t, f.kind, .None, "k stays below 2")

    // empty and reversed constant ranges run zero times
    v, f = call_chk(t, m, "zero_trip", nil)
    expect_fault(t, f.kind, .None, "zero trips")
    testing.expect_value(t, v.i, 0)
    for l in top_loops(ir.find_proc(m, "zero_trip")^) {
        testing.expect_value(t, l.bound.kind, ir.Loop_Bound_Kind.Static_Range)
        testing.expect_value(t, l.bound.limit, 0) // 5..<5 and 7..<3 never run
    }

    // recursion: no decrease, then a decrease that goes through zero
    _, f = call_chk(t, m, "loop_forever", nil, vi(5))
    expect_fault(t, f.kind, .Measure_Not_Decreasing, "f(n) = f(n)")
    sem_lines := strings.split_lines(SEM_SRC, context.temp_allocator)
    testing.expect(t, f.span.start_line >= 1 && strings.contains(sem_lines[f.span.start_line - 1], "return loop_forever(n)"),
        "the fault is located at the recursive call")
    v, f = call_chk(t, m, "loop_forever", nil, vi(100))
    expect_fault(t, f.kind, .None, "base case before the recursive call")
    v, f = call_chk(t, m, "down_signed", nil, vi(4))
    expect_fault(t, f.kind, .None, "down_signed 4")
    _, f = call_chk(t, m, "down_signed", nil, vi(-3))
    expect_fault(t, f.kind, .Measure_Negative, "negative measure on entry")
    // pong(n) calls ping(n - 1), but ping(n) calls pong(n): the pair does not decrease at ping -> pong
    _, f = call_chk(t, m, "ping", nil, vi(3))
    expect_fault(t, f.kind, .Measure_Not_Decreasing, "mutual group without a decrease")
}

// ---------------------------------------------------------------- rejections with positions

@(test)
test_stage11_rejections_with_positions :: proc(t: ^testing.T) {
    Case :: struct {
        src:      string,
        expected: []string,
    }
    HEAD :: "package t\nimport \"raven:spec\"\n"
    cases := []Case {
        // labeled branches
        {HEAD + "f :: proc(n: u32) {\n    o: for i in u32(0) ..< 3 {\n        break o\n    }\n}\n", {"E_BRANCH_LABEL 5:9"}},
        {HEAD + "f :: proc(n: u32) {\n    o: for i in u32(0) ..< 3 {\n        continue o\n    }\n}\n", {"E_BRANCH_LABEL 5:9"}},
        // break leaves a switch, not the loop
        {HEAD + "f :: proc(n: u32) -> u32 {\n    k: u32 = 0\n    for i in u32(0) ..< 3 {\n        switch i {\n        case 1:\n            break\n        case:\n            k += 1\n        }\n    }\n    return k\n}\n", {"E_BRANCH 8:13"}},
        // ... but continue inside a switch is fine; outside a loop both are rejected
        {HEAD + "f :: proc(n: u32) {\n    break\n}\n", {"E_BRANCH 4:5"}},
        {HEAD + "f :: proc(n: u32) {\n    continue\n}\n", {"E_BRANCH 4:5"}},
        {HEAD + "f :: proc(n: u32) -> u32 {\n    switch n {\n    case 1:\n        fallthrough\n    case:\n        return 0\n    }\n    return 1\n}\n", {"E_BRANCH 6:9"}},
        // loop termination
        {HEAD + "f :: proc(n: u32) {\n    for {\n        break\n    }\n}\n", {"E_LOOP_UNBOUNDED 4:5"}},
        {HEAD + "f :: proc(n: u32) {\n    k := n\n    for k > 0 {\n        k -= 1\n    }\n}\n", {"E_LOOP_NO_TERMINATION 5:5"}},
        {HEAD + "f :: proc(n: u32) {\n    for i in uintptr(0) ..< 4 {\n    }\n}\n", {"E_PLATFORM_INT 4:14"}},
        {HEAD + "f :: proc(n: u32) {\n    k := n\n    for k > 0 {\n        spec.bound(n)\n        k -= 1\n    }\n}\n", {"E_NOT_CONST 6:20"}},
        {HEAD + "f :: proc(n: u32) {\n    k := n\n    for k > 0 {\n        spec.bound(0)\n        k -= 1\n    }\n}\n", {"E_SPEC_INVALID 6:20"}},
        {HEAD + "f :: proc(n: u32) {\n    k := n\n    for k > 0 {\n        spec.decreases(k)\n        k -= 1\n        spec.invariant(k < n)\n    }\n}\n", {"E_SPEC_PLACEMENT 8:9"}},
        // the range index is immutable
        {HEAD + "f :: proc(n: u32) {\n    for i in u32(0) ..< 3 {\n        i = 7\n    }\n}\n", {"E_LOOP 4:5"}},
        // spec expressions are pure
        {HEAD + "g :: proc(n: u32) -> u32 { return n }\nf :: proc(n: u32) {\n    k := n\n    for k > 0 {\n        spec.decreases(g(k))\n        k -= 1\n    }\n}\n", {"E_SPEC_INVALID 7:24"}},
        // recursion
        {HEAD + "f :: proc(n: u32) -> u32 {\n    if n == 0 {\n        return 0\n    }\n    return f(n - 1)\n}\n", {"E_RECURSION_NO_MEASURE 3:1"}},
        {HEAD + "f :: proc(n: u32) -> u32 {\n    spec.bound(4)\n    if n == 0 {\n        return 0\n    }\n    return f(n - 1)\n}\n", {"E_RECURSION_NO_MEASURE 3:1"}},
        {HEAD + "f :: proc(n: u32) -> u32 {\n    spec.decreases(n)\n    if n == 0 {\n        return 0\n    }\n    return g(n - 1)\n}\ng :: proc(n: u32) -> u32 {\n    if n == 0 {\n        return 0\n    }\n    return f(n - 1)\n}\n", {"E_RECURSION_NO_MEASURE 10:1"}},
        {HEAD + "f :: proc(n: u32) -> u32 {\n    spec.decreases(n)\n    spec.bound(4)\n    if n == 0 {\n        return 0\n    }\n    return g(n - 1)\n}\ng :: proc(n: u32) -> u32 {\n    spec.decreases(n)\n    spec.bound(5)\n    if n == 0 {\n        return 0\n    }\n    return f(n - 1)\n}\n", {"E_SPEC_INVALID 11:1"}},
        {HEAD + "f :: proc(n: u32) -> u32 {\n    spec.decreases(n)\n    return n\n}\n", {"E_SPEC_PLACEMENT 4:5"}},
        {HEAD + "f :: proc(n: u32) -> u32 {\n    spec.invariant(n > 0)\n    return n\n}\n", {"E_SPEC_INVALID 4:5"}},
        {HEAD + "f :: proc(n: bool) -> u32 {\n    spec.decreases(n)\n    return 0\n}\n", {"E_SPEC_INVALID 4:20", "E_SPEC_PLACEMENT 4:5"}},
    }
    for cs in cases {
        m := ir.load_source("t.odin", cs.src, ADV)
        defer ir.destroy_module(m)
        got := make([]string, len(m.diags), context.temp_allocator)
        for d, i in m.diags {
            got[i] = fmt.tprintf("%v %d:%d", d.code, d.span.start_line, d.span.start_col)
        }
        slice.sort(got)
        want := slice.clone(cs.expected, context.temp_allocator)
        slice.sort(want)
        testing.expectf(t, slice.equal(got, want), "source %q: diagnostics %v, expected %v", cs.src, got, want)
        for d in m.diags {
            testing.expectf(t, len(d.message) > 10, "diagnostic %v needs a meaningful message, got %q", d.code, d.message)
        }
    }
    // break / continue are only a core-fragment error when they appear at all
    core := ir.load_source("t.odin", "package t\nf :: proc(n: u32) {\n    break\n}\n")
    defer ir.destroy_module(core)
    testing.expect(t, len(core.diags) == 1 && core.diags[0].code == .E_BRANCH, "core: break stays E_BRANCH")
}

@(test)
test_recursion_group_numbering_and_loop_state :: proc(t: ^testing.T) {
    src := `package t
import "raven:spec"

St :: struct { n: u32, xs: [3]u32 }

leaf :: proc(x: u32) -> u32 { return x }

a :: proc(n: u32) -> u32 {
    spec.decreases(n)
    if n == 0 { return 0 }
    return b(n - 1)
}

b :: proc(n: u32) -> u32 {
    spec.decreases(n)
    if n == 0 { return 0 }
    return a(n - 1)
}

c :: proc(n: u32) -> u32 {
    spec.decreases(n)
    spec.bound(3)
    if n == 0 { return leaf(0) }
    return c(n - 1)
}

mark :: proc(xs: []u32, v: u32) {
    xs[0] = v
}

work :: proc(s: ^St, xs: []u32, ys: []u32) -> u32 {
    outer: u32 = 0
    for outer < 2 {
        spec.decreases(2 - outer)
        inner: u32 = outer
        s.xs[outer] = inner
        mark(xs, outer)
        outer += 1
        if outer == 5 {
            break
        }
    }
    return outer
}
`
    m := load_src(t, src)
    defer ir.destroy_module(m)
    A, B, C, leaf := ir.find_proc(m, "a"), ir.find_proc(m, "b"), ir.find_proc(m, "c"), ir.find_proc(m, "leaf")
    testing.expect(t, A.is_recursive && B.is_recursive && C.is_recursive && !leaf.is_recursive, "recursion flags")
    testing.expect_value(t, A.scc_id, B.scc_id)
    testing.expect(t, A.scc_id != C.scc_id && A.scc_id != leaf.scc_id && C.scc_id != leaf.scc_id, "distinct groups")
    testing.expect_value(t, A.scc_id, 1) // numbered in order of the first procedure: leaf is 0
    testing.expect_value(t, C.scc_id, 2)
    gaps := ir.find_bound_gaps(m, context.temp_allocator)
    testing.expect_value(t, len(gaps), 3) // a, b: no bound; the work loop has a measure but no bound
    // the loop state is explicit: which locals, whether the ^State and which slice parameters are written
    work := ir.find_proc(m, "work")
    l := top_loops(work^)[0]
    ids := make([dynamic]string, context.temp_allocator)
    for id in l.state_locals {
        append(&ids, work.locals[id].name)
    }
    testing.expect(t, slice.equal(ids[:], []string{"outer"}), "`inner` is declared inside the loop, so it is not loop state")
    testing.expect(t, l.mutates_state, "s.xs[outer] writes the state")
    testing.expect(t, l.has_break && !l.has_return, "break, no return")
    borrowed := make([dynamic]string, context.temp_allocator)
    for id in l.mut_borrows {
        append(&borrowed, work.locals[id].name)
    }
    testing.expect(t, slice.equal(borrowed[:], []string{"xs"}), "xs is written through the callee `mark`; ys is not")
}

@(test)
test_no_leaks_on_loop_modules :: proc(t: ^testing.T) {
    for _ in 0 ..< 10 {
        for pkg in ([?]string{"tests/parity_native/packages/03_loop_static_range", "tests/parity_native/packages/04_loop_while_decreases", "tests/parity_native/packages/05_recursion_bounded", "tests/parity_native/packages/06_recursion_unbounded", "tests/adv_corpus/stage11/valid/loops"}) {
            m := ir.load_path(strings.concatenate({ROOT, pkg}, context.temp_allocator), ADV)
            testing.expect(t, ir.module_ok(m), "module loads")
            json := ir.module_to_json(m, context.temp_allocator)
            testing.expect(t, len(json) > 100, "json")
            ir.destroy_module(m)
        }
    }
}

@(test)
test_sampling_limit_does_not_become_program_fault :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/adv_corpus/stage11/valid/loops")
    defer ir.destroy_module(m)
    budget := ir.Vector_Budget{steps = 4}
    args := []ir.Value{vi(17)}
    _, _, fault, called := ir.call_proc_borrows(m, "sum_odd", nil, args, {}, context.temp_allocator, &budget)
    testing.expect(t, !called && budget.exhausted && fault.kind == .None)
    // The same input succeeds with no sampling limit. Only the explicit
    // spec.bound on the capped variant can produce a Bound_Exceeded outcome.
    _, f, ok := ir.call_proc(m, "sum_odd", nil, args, context.temp_allocator)
    testing.expect(t, ok && f.kind == .None)
    budget = ir.Vector_Budget{steps = 100}
    _, _, fault, called = ir.call_proc_borrows(m, "sum_odd_capped", nil, args, {}, context.temp_allocator, &budget)
    testing.expect(t, called && !budget.exhausted && fault.kind == .Bound_Exceeded)
}
