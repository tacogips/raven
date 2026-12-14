package adv_tests

// Stage 14 tests: the unified native parity corpus (tests/parity_native, packages 01..10) run through the real
// frontend (core:odin/parser) and the IR evaluator.
//
// Part 1 ("replay"): for every package the evaluator replays exactly the in-domain vector sequence of its native
// runner (runners/NN_*/main.odin) and prints the lines in the runner's format to .raven/adv14/NN_name.ir. The Python
// gate (tests/adv_stage14.py) diffs that file against the independent Python model (`reference.py NN`) and against
// the native runner's stdout, so evaluator == native == reference. Out-of-domain vectors are run too: the fault
// kind must be the one `reference.py NN --faults` declares and the state must be unchanged afterwards (atomic
// rollback). They are written to NN_name.faults ("FAULT <id> <Fault_Kind>"), also diffed by the gate.
//
// Part 2 ("sweeps"): whole input domains against small oracles written here from the specification (Euclid on
// big integers, linear scans, slice arithmetic), not from the Odin text.
//
// Run with (see tests/adv_stage14.py):
//   odin test ir/adv_tests -collection:raven=tests/parity_native -collection:advc=tests/adv_corpus \
//        -custom-attribute:raven_checked,raven_wrap -define:RAVEN_RUNTIME_CHECKS=true

import ir ".."
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

OUT14 :: #config(RAVEN_PARITY_OUT, ROOT + ".raven/adv14/")
PKGS14 :: ROOT + "tests/parity_native/packages/"

Run14 :: struct {
    t:      ^testing.T,
    m:      ^ir.Module,
    lines:  [dynamic]string,
    faults: [dynamic]string,
}

open14 :: proc(t: ^testing.T, dir: string) -> Run14 {
    m := ir.load_path(strings.concatenate({PKGS14, dir}, context.temp_allocator), ADV)
    for d in m.diags {
        testing.expectf(t, false, "unexpected diagnostic: %s", ir.format_diagnostic(d))
    }
    return Run14{t = t, m = m, lines = make([dynamic]string, context.temp_allocator), faults = make([dynamic]string, context.temp_allocator)}
}

close14 :: proc(r: ^Run14, name: string) {
    text := strings.concatenate({strings.join(r.lines[:], "\n", context.temp_allocator), "\n"}, context.temp_allocator)
    ftext := strings.concatenate({strings.join(r.faults[:], "\n", context.temp_allocator), len(r.faults) > 0 ? "\n" : ""}, context.temp_allocator)
    if !os.is_directory(OUT14) {
        os.make_directory_all(OUT14)
    }
    e1 := os.write_entire_file(strings.concatenate({OUT14, name, ".ir"}, context.temp_allocator), transmute([]byte)text)
    e2 := os.write_entire_file(strings.concatenate({OUT14, name, ".faults"}, context.temp_allocator), transmute([]byte)ftext)
    testing.expectf(r.t, e1 == nil && e2 == nil, "cannot write the evaluator output under %s (run tests/adv_stage14.py)", OUT14)
    ir.destroy_module(r.m)
}

emit14 :: proc(r: ^Run14, format: string, args: ..any) {
    append(&r.lines, fmt.aprintf(format, ..args, allocator = context.temp_allocator))
}

// a call that must not fault
ok14 :: proc(r: ^Run14, name: string, state: ^ir.Value, args: ..ir.Value) -> ir.Value {
    ret, f, ok := ir.call_proc_with(r.m, name, state, args, CHK, context.temp_allocator)
    testing.expectf(r.t, ok, "call of %s was refused", name)
    testing.expectf(r.t, f.kind == .None, "%s: unexpected fault %v", name, f.kind)
    return ret
}

// a call that must fault with `want`, leaving the state as it was
fault14 :: proc(r: ^Run14, id: string, want: ir.Fault_Kind, name: string, state: ^ir.Value, args: ..ir.Value) {
    pre: ir.Value
    if state != nil {
        pre = ir.clone_value(state^, context.temp_allocator)
    }
    _, f, ok := ir.call_proc_with(r.m, name, state, args, CHK, context.temp_allocator)
    testing.expectf(r.t, ok, "call of %s was refused", name)
    testing.expectf(r.t, f.kind == want, "fault:%s: %v, expected %v", id, f.kind, want)
    testing.expectf(r.t, state == nil || ir.values_equal(pre, state^), "fault:%s: the faulting call changed the state (no atomic rollback)", id)
    append(&r.faults, fmt.aprintf("FAULT %s %v", id, f.kind, allocator = context.temp_allocator))
}

// ---------------------------------------------------------------- value construction and printing

b14 :: proc(x: bool) -> string {
    return x ? "true" : "false"
}

bv14 :: proc(v: ir.Value) -> string {
    return b14(v.i != 0)
}

// "[a, b, c]" of an array of integers (what fmt prints for the native array)
ilist14 :: proc(v: ir.Value) -> string {
    sb := strings.builder_make(context.temp_allocator)
    strings.write_string(&sb, "[")
    for e, i in v.elems {
        if i > 0 {
            strings.write_string(&sb, ", ")
        }
        fmt.sbprintf(&sb, "%d", e.i)
    }
    strings.write_string(&sb, "]")
    return strings.to_string(sb)
}

ints14 :: proc(xs: ..i128) -> ir.Value {
    es := make([]ir.Value, len(xs), context.temp_allocator)
    for x, i in xs {
        es[i] = ir.value_int(x)
    }
    return varr(..es)
}

a8x14 :: proc(xs: [8]i128) -> ir.Value {
    xs := xs
    return ints14(..xs[:])
}

U32MAX :: i128(4294967295)

// ---------------------------------------------------------------- 01_fixed_arrays

grid14 :: proc(cells: [2][3]i128, totals: [2]i128) -> ir.Value {
    c := cells
    t := totals
    return vstruct(varr(ints14(..c[0][:]), ints14(..c[1][:])), ints14(..t[:]))
}

show01 :: proc(r: ^Run14, tag: string, g: ir.Value) {
    rows := g.fields[0].elems
    emit14(r, "%s cells=[%s, %s] totals=%s", tag, ilist14(rows[0]), ilist14(rows[1]), ilist14(g.fields[1]))
}

@(test)
test_s14_01_fixed_arrays_replay :: proc(t: ^testing.T) {
    r := open14(t, "01_fixed_arrays")
    base := grid14({{1, -2, 3}, {100, 200, -300}}, {2, 0})
    emit14(&r, "get00 %d", ok14(&r, "grid_get", nil, base, vi(0), vi(0)).i)
    emit14(&r, "get12 %d", ok14(&r, "grid_get", nil, base, vi(1), vi(2)).i)
    g := ir.clone_value(base, context.temp_allocator)
    ok14(&r, "grid_add_cell", &g, vi(0), vi(1), vi(5))
    show01(&r, "add01+5", g)
    ok14(&r, "grid_add_cell", &g, vi(1), vi(2), vi(-700))
    show01(&r, "add12-700", g)
    ok14(&r, "grid_add_cell", &g, vi(1), vi(0), vi(32667))
    show01(&r, "add10+32667", g)
    ok14(&r, "grid_zero", &g)
    show01(&r, "zero", g)
    // out of domain: rows are 2 and columns 3; the i16 cell 200 + 32600 overflows
    fault14(&r, "get_row_oob", .Index_OOB, "grid_get", nil, base, vi(2), vi(0))
    fault14(&r, "get_col_oob", .Index_OOB, "grid_get", nil, base, vi(0), vi(3))
    fault14(&r, "add_overflow_i16", .Overflow, "grid_add_cell", &base, vi(1), vi(1), vi(32600))
    close14(&r, "01_fixed_arrays")
}

// ---------------------------------------------------------------- 02_slices

buf14 :: proc(xs: ..i128) -> ir.Value {
    return vstruct(ints14(..xs))
}

@(test)
test_s14_02_slices_replay :: proc(t: ^testing.T) {
    r := open14(t, "02_slices")
    base := buf14(5, 50, 7, 70, 9, 90)
    emit14(&r, "window_sum[0,6) %d", ok14(&r, "window_sum", nil, base, vi(0), vi(6)).i)
    emit14(&r, "window_sum[2,4) %d", ok14(&r, "window_sum", nil, base, vi(2), vi(4)).i)
    emit14(&r, "window_sum[3,3) %d", ok14(&r, "window_sum", nil, base, vi(3), vi(3)).i)
    b := ir.clone_value(base, context.temp_allocator)
    ok14(&r, "clamp_window", &b, vi(1), vi(5), vi(10))
    emit14(&r, "clamp[1,5)<=10 %s", ilist14(b.fields[0]))
    ok14(&r, "clamp_window", &b, vi(0), vi(6), vi(8))
    emit14(&r, "clamp[0,6)<=8 %s", ilist14(b.fields[0]))
    ok14(&r, "clamp_window", &b, vi(4), vi(4), vi(0))
    emit14(&r, "clamp[4,4)<=0 %s", ilist14(b.fields[0]))
    xs := ints14(4, 5, 6)
    emit14(&r, "slice_sum %d", ok14(&r, "slice_sum", nil, ir.value_slice(xs.elems[:])).i)
    fault14(&r, "lo_gt_hi", .Slice_OOB, "clamp_window", &base, vi(3), vi(2), vi(10))
    fault14(&r, "hi_7", .Slice_OOB, "clamp_window", &base, vi(0), vi(7), vi(10))
    close14(&r, "02_slices")
}

// ---------------------------------------------------------------- 03_loop_static_range

@(test)
test_s14_03_loop_static_range_replay :: proc(t: ^testing.T) {
    r := open14(t, "03_loop_static_range")
    a := a8x14({3, 0, 9, 4, 0, 12, 1, 7})
    z := a8x14({})
    m := a8x14({U32MAX, U32MAX, U32MAX, U32MAX, U32MAX, U32MAX, U32MAX, U32MAX})
    for th in ([?]i128{0, 3, 8, 12, U32MAX}) {
        emit14(&r, "count_above %d %d", th, ok14(&r, "count_above", nil, a, vi(th)).i)
        emit14(&r, "first_gt %d %d", th, ok14(&r, "first_gt", nil, a, vi(th)).i)
    }
    emit14(&r, "count_above zeros %d", ok14(&r, "count_above", nil, z, vi(0)).i)
    emit14(&r, "first_gt zeros %d", ok14(&r, "first_gt", nil, z, vi(0)).i)
    emit14(&r, "count_above max %d", ok14(&r, "count_above", nil, m, vi(0)).i)
    for st in ([?]i128{4, 9, 12, 99}) {
        emit14(&r, "sum_until %d %d", st, ok14(&r, "sum_until", nil, a, vi(st)).i)
    }
    emit14(&r, "sum_until max %d", ok14(&r, "sum_until", nil, m, vi(5)).i)
    emit14(&r, "sum_until zero-stop %d", ok14(&r, "sum_until", nil, a, vi(0)).i)
    close14(&r, "03_loop_static_range") // total on every [8]u32: no fault vectors
}

// ---------------------------------------------------------------- 04_loop_while_decreases

@(test)
test_s14_04_loop_while_decreases_replay :: proc(t: ^testing.T) {
    r := open14(t, "04_loop_while_decreases")
    a := a8x14({1, 3, 5, 7, 9, 11, 13, 15})
    for tg in ([?]i128{1, 3, 5, 7, 9, 11, 13, 15, 0, 4, 16}) {
        emit14(&r, "bsearch %d %d", tg, ok14(&r, "bsearch_u32", nil, a, vi(tg)).i)
    }
    emit14(&r, "tight hit %d", ok14(&r, "bsearch_tight_bound", nil, a, vi(9)).i)
    emit14(&r, "tight hit2 %d", ok14(&r, "bsearch_tight_bound", nil, a, vi(5)).i)
    for s in ([?]i128{1, 2, 3, 7, 8, 100, U32MAX}) {
        emit14(&r, "strided_sum %d %d", s, ok14(&r, "strided_sum", nil, a, vi(s)).i)
    }
    fault14(&r, "strided_zero", .Measure_Not_Decreasing, "strided_sum", nil, a, vi(0))
    fault14(&r, "tight_bound_absent", .Bound_Exceeded, "bsearch_tight_bound", nil, a, vi(0))
    close14(&r, "04_loop_while_decreases")
}

// ---------------------------------------------------------------- 05_recursion_bounded

@(test)
test_s14_05_recursion_bounded_replay :: proc(t: ^testing.T) {
    r := open14(t, "05_recursion_bounded")
    pairs := [?][2]i128{{48, 18}, {18, 48}, {0, 0}, {7, 0}, {0, 9}, {17, 5}, {832040, 514229}, {U32MAX, U32MAX - 1}}
    for pr in pairs {
        emit14(&r, "gcd %d %d %d", pr[0], pr[1], ok14(&r, "gcd_u32", nil, vi(pr[0]), vi(pr[1])).i)
    }
    for n in ([?]i128{0, 1, 2, 7, 10, 15, 16}) {
        emit14(&r, "even/odd %d %s %s", n, bv14(ok14(&r, "is_even_u16", nil, vi(n))), bv14(ok14(&r, "is_odd_u16", nil, vi(n))))
    }
    fault14(&r, "even_20", .Bound_Exceeded, "is_even_u16", nil, vi(20))
    fault14(&r, "gcd_fib46_45", .Bound_Exceeded, "gcd_u32", nil, vi(1836311903), vi(1134903170))
    close14(&r, "05_recursion_bounded")
}

// ---------------------------------------------------------------- 06_recursion_unbounded

@(test)
test_s14_06_recursion_unbounded_replay :: proc(t: ^testing.T) {
    r := open14(t, "06_recursion_unbounded")
    pairs := [?][2]i128{{48, 18}, {0, 0}, {7, 0}, {2971215073, 1836311903}, {U32MAX, U32MAX - 1}, {4294967295, 1}, {1000000007, 998244353}}
    for pr in pairs {
        emit14(&r, "gcd_unbounded %d %d %d", pr[0], pr[1], ok14(&r, "gcd_unbounded", nil, vi(pr[0]), vi(pr[1])).i)
    }
    close14(&r, "06_recursion_unbounded") // total: no fault vectors
}

// ---------------------------------------------------------------- 07_generics_monomorph

buf4_14 :: proc(count: i128, xs: ..i128) -> ir.Value {
    return vstruct(ints14(..xs), vi(count))
}

@(test)
test_s14_07_generics_monomorph_replay :: proc(t: ^testing.T) {
    r := open14(t, "07_generics_monomorph")
    c := proc(r: ^Run14, name: string, x, lo, hi: i128) -> i128 {
        return ok14(r, name, nil, vi(x), vi(lo), vi(hi)).i
    }
    emit14(&r, "clamp_u32 %d %d %d", c(&r, "clamp_u32", 5, 10, 20), c(&r, "clamp_u32", 15, 10, 20), c(&r, "clamp_u32", 25, 10, 20))
    emit14(&r, "clamp_i16 %d %d %d", c(&r, "clamp_i16", -5, -3, 3), c(&r, "clamp_i16", 0, -3, 3), c(&r, "clamp_i16", 32767, -3, 3))
    b := buf4_14(0, 0, 0, 0, 0)
    for v in ([?]i128{4000000000, 200000000, 7, 9, 11}) {
        ok := ok14(&r, "push_u32", &b, vi(v))
        emit14(&r, "push_u32 %d %s %d", v, bv14(ok), b.fields[1].i)
    }
    emit14(&r, "buf4 %s %d", ilist14(b.fields[0]), b.fields[1].i)
    cb := buf4_14(0, 0, 0, 0, 0)
    for v in ([?]i128{4000000000, 200000000, 94967295}) {
        ok14(&r, "push_u32", &cb, vi(v))
    }
    emit14(&r, "total_u32 %d", ok14(&r, "total_u32", nil, cb).i)
    d := buf4_14(0, 0, 0, 0)
    for v in ([?]i128{30000, -30000, 123, 5}) {
        ok := ok14(&r, "push_i16", &d, vi(v))
        emit14(&r, "push_i16 %d %s %d", v, bv14(ok), d.fields[1].i)
    }
    emit14(&r, "buf3 %s %d", ilist14(d.fields[0]), d.fields[1].i)
    emit14(&r, "total_i16 %d", ok14(&r, "total_i16", nil, d).i)
    // the same three values: the i16 instantiation overflows, the u32 one is fine (width fidelity)
    wide3 := buf4_14(3, 30000, 30000, 1)
    wide4 := buf4_14(3, 30000, 30000, 1, 0)
    testing.expect_value(t, ok14(&r, "total_u32", nil, wide4).i, 60001)
    fault14(&r, "total_i16_overflow", .Overflow, "total_i16", nil, wide3)
    close14(&r, "07_generics_monomorph")
}

// ---------------------------------------------------------------- 08_borrows_disjoint

pair_arr14 :: proc(a, b: i128, xs: ..i128) -> ir.Value {
    return vstruct(ints14(..xs), vi(a), vi(b))
}

show08 :: proc(r: ^Run14, tag: string, s: ir.Value) {
    cs := ok14(r, "checksum", nil, s).i
    emit14(r, "%s arr=%s a=%d b=%d checksum=%d", tag, ilist14(s.fields[0]), s.fields[1].i, s.fields[2].i, cs)
}

@(test)
test_s14_08_borrows_disjoint_replay :: proc(t: ^testing.T) {
    r := open14(t, "08_borrows_disjoint")
    base := pair_arr14(1, 2, 10, 20, 30, 40)
    s := ir.clone_value(base, context.temp_allocator)
    show08(&r, "init", s)
    ok14(&r, "swap_fields", &s)
    show08(&r, "swap_fields", s)
    emit14(&r, "swap_guarded(0,3) %s", bv14(ok14(&r, "swap_guarded", &s, vi(0), vi(3))))
    show08(&r, "after", s)
    emit14(&r, "swap_guarded(2,2) %s", bv14(ok14(&r, "swap_guarded", &s, vi(2), vi(2))))
    show08(&r, "noop", s)
    for step in ([?]struct {
            tag: string,
            mid: i128,
        }{{"add_halves2", 2}, {"add_halves0", 0}, {"add_halves4", 4}, {"add_halves1", 1}}) {
        tt := ir.clone_value(base, context.temp_allocator)
        ok14(&r, "add_halves", &tt, vi(step.mid))
        show08(&r, step.tag, tt)
    }
    // the borrowed scalars: swap_u32 takes two places and writes both back
    _, outs, f, ok := ir.call_proc_borrows(r.m, "swap_u32", nil, {vi(7), vi(9)}, CHK, context.temp_allocator)
    testing.expect(t, ok && f.kind == .None && len(outs) == 2, "swap_u32")
    emit14(&r, "swap_u32 %d %d", outs[0].i, outs[1].i)
    _, outs2, f2, ok2 := ir.call_proc_borrows(r.m, "swap_u32", nil, {outs[0], outs[1]}, CHK, context.temp_allocator)
    testing.expect(t, ok2 && f2.kind == .None && len(outs2) == 2, "swap_u32 twice")
    emit14(&r, "swap_u32 twice %d %d", outs2[0].i, outs2[1].i)
    fault14(&r, "swap_oob", .Index_OOB, "swap_guarded", &s, vi(99), vi(0))
    fault14(&r, "mid_gt_len", .Slice_OOB, "add_halves", &s, vi(5))
    close14(&r, "08_borrows_disjoint")
}

// ---------------------------------------------------------------- 09_borrowed_writeback

slot14 :: proc(h: i128, a: bool) -> ir.Value {
    return vstruct(vi(h), ir.value_bool(a))
}

table14 :: proc(sl: ..ir.Value) -> ir.Value {
    return vstruct(varr(..sl))
}

show09 :: proc(r: ^Run14, tag: string, tb: ir.Value) {
    sb := strings.builder_make(context.temp_allocator)
    strings.write_string(&sb, tag)
    for s in tb.fields[0].elems {
        fmt.sbprintf(&sb, " (%d,%s)", s.fields[0].i, bv14(s.fields[1]))
    }
    append(&r.lines, strings.to_string(sb))
}

@(test)
test_s14_09_borrowed_writeback_replay :: proc(t: ^testing.T) {
    r := open14(t, "09_borrowed_writeback")
    base := table14(slot14(5, false), slot14(0, false), slot14(9, true), slot14(1, false))
    tb := ir.clone_value(base, context.temp_allocator)
    emit14(&r, "bump(0,lim5) %s", bv14(ok14(&r, "bump_or_abort", &tb, vi(0), vi(5))))
    show09(&r, "early_return", tb)
    emit14(&r, "bump(1,lim5) %s", bv14(ok14(&r, "bump_or_abort", &tb, vi(1), vi(5))))
    show09(&r, "normal", tb)
    emit14(&r, "bump(2,lim10) %s", bv14(ok14(&r, "bump_or_abort", &tb, vi(2), vi(10))))
    show09(&r, "exact_lim", tb)

    zt := table14(slot14(0, false), slot14(0, false), slot14(0, false), slot14(0, false))
    org := vstruct(varr(zt, zt), vi(0))
    ok14(&r, "nested_bump", &org, vi(1), vi(2))
    ok14(&r, "nested_bump", &org, vi(1), vi(2))
    ok14(&r, "nested_bump", &org, vi(0), vi(3))
    a := org.fields[0].elems[1].fields[0].elems[2]
    c := org.fields[0].elems[0].fields[0].elems[3]
    emit14(&r, "org total %d t1s2 %d %s t0s3 %d %s", org.fields[1].i, a.fields[0].i, bv14(a.fields[1]), c.fields[0].i, bv14(c.fields[1]))

    pr := vstruct(slot14(2, false), slot14(10, false))
    ok14(&r, "sibling_update", &pr)
    emit14(&r, "sibling %d %s %d %s", pr.fields[0].fields[0].i, bv14(pr.fields[0].fields[1]), pr.fields[1].fields[0].i, bv14(pr.fields[1].fields[1]))

    u := ir.clone_value(base, context.temp_allocator)
    ok14(&r, "fault_mid_borrow", &u, vi(3), vi(7))
    show09(&r, "mid_ok", u)

    // the +1 on slot 0 happens before the division; a Div_By_Zero must take it back
    fault14(&r, "div_zero_mid_borrow", .Div_By_Zero, "fault_mid_borrow", &u, vi(0), vi(0))
    fault14(&r, "borrow_oob", .Index_OOB, "bump_or_abort", &u, vi(10), vi(5))
    close14(&r, "09_borrowed_writeback")
}

// ---------------------------------------------------------------- 10_ring_scheduler

task14 :: proc(id, prio, runs: i128, act: bool) -> ir.Value {
    return vstruct(vi(id), vi(prio), vi(runs), ir.value_bool(act))
}

sched14_zero :: proc() -> ir.Value {
    z := task14(0, 0, 0, false)
    return vstruct(vstruct(varr(z, z, z, z), vi(0)), vi(0), vi(0))
}

policy14 :: proc(max_runs, quantum: i128) -> ir.Value {
    return vstruct(vi(max_runs), vi(quantum))
}

fresh14 :: proc(r: ^Run14) -> ir.Value {
    s := sched14_zero()
    ok14(r, "sched_admit", &s, vi(1), vi(5))
    ok14(r, "sched_admit", &s, vi(2), vi(9))
    ok14(r, "sched_admit", &s, vi(3), vi(2))
    return s
}

show10 :: proc(r: ^Run14, tag: string, s: ir.Value) {
    tasks := s.fields[0]
    count := tasks.fields[1].i
    sb := strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&sb, "%s count=%d active=%d ticks=%d", tag, count, s.fields[2].i, s.fields[1].i)
    for i in 0 ..< int(count) {
        tk := tasks.fields[0].elems[i]
        fmt.sbprintf(&sb, " [id=%d prio=%d runs=%d act=%s]", tk.fields[0].i, tk.fields[1].i, tk.fields[2].i, bv14(tk.fields[3]))
    }
    append(&r.lines, strings.to_string(sb))
}

@(test)
test_s14_10_ring_scheduler_replay :: proc(t: ^testing.T) {
    r := open14(t, "10_ring_scheduler")
    s := fresh14(&r)
    show10(&r, "admit3", s)
    emit14(&r, "admit4 %s", bv14(ok14(&r, "sched_admit", &s, vi(4), vi(7))))
    emit14(&r, "admit5 %s", bv14(ok14(&r, "sched_admit", &s, vi(5), vi(1))))
    show10(&r, "full", s)
    emit14(&r, "max_prio %d", ok14(&r, "sched_max_prio", nil, s).i)
    pol := policy14(3, 1)
    emit14(&r, "run0 %s", bv14(ok14(&r, "sched_run", &s, pol, vi(0))))
    show10(&r, "run0", s)
    ok14(&r, "sched_run_all", &s, pol)
    show10(&r, "run_all", s)
    ok14(&r, "sched_drain", &s, pol, vi(8))
    show10(&r, "drain8", s)

    u := fresh14(&r)
    big := policy14(2, 2)
    emit14(&r, "early_finish %s", bv14(ok14(&r, "sched_run", &u, big, vi(1))))
    show10(&r, "early_finish", u)
    ok14(&r, "sched_compact", &u, vi(0), vi(2))
    show10(&r, "compact[0,2)", u)
    ok14(&r, "sched_compact", &u, vi(2), vi(2))
    show10(&r, "compact[2,2)", u)
    ok14(&r, "sched_compact", &u, vi(0), vi(4))
    show10(&r, "compact[0,4)", u)
    emit14(&r, "max_prio after %d", ok14(&r, "sched_max_prio", nil, u).i)

    fs := fresh14(&r)
    fault14(&r, "run_oob", .Index_OOB, "sched_run", &fs, policy14(10, 1), vi(10))
    fault14(&r, "compact_slice_oob", .Slice_OOB, "sched_compact", &fs, vi(1), vi(5))
    fault14(&r, "drain_bound", .Bound_Exceeded, "sched_drain", &fs, policy14(100, 0), vi(9))
    ok14(&r, "sched_run", &fs, policy14(100, 1), vi(0)) // runs = 1 ...
    fault14(&r, "run_overflow", .Overflow, "sched_run", &fs, policy14(100, U32MAX), vi(0)) // ... + u32::MAX
    close14(&r, "10_ring_scheduler")
}

// ================================================================ part 2: sweeps against independent oracles

// Euclid on big integers and its number of steps (= recursive calls of the Odin procedure)
euclid14 :: proc(a, b: i128) -> (g: i128, steps: int) {
    x, y := a, b
    for y != 0 {
        x, y = y, x % y
        steps += 1
    }
    return x, steps
}

Sweep14 :: struct {
    t:     ^testing.T,
    m:     ^ir.Module,
    cases: int,
}

// call and compare: `want_fault` None means the result must be `want`
sw14 :: proc(s: ^Sweep14, what: string, want: i128, want_fault: ir.Fault_Kind, name: string, args: ..ir.Value) {
    ret, f, ok := ir.call_proc_with(s.m, name, nil, args, CHK, context.temp_allocator)
    s.cases += 1
    if !ok {
        testing.expectf(s.t, false, "%s: call refused", what)
        return
    }
    if f.kind != want_fault {
        testing.expectf(s.t, false, "%s: fault %v, expected %v", what, f.kind, want_fault)
    } else if want_fault == .None && ret.i != want {
        testing.expectf(s.t, false, "%s: result %d, expected %d", what, ret.i, want)
    }
}

@(test)
test_s14_sweep_recursion_against_euclid :: proc(t: ^testing.T) {
    vals := [?]i128{0, 1, 2, 3, 5, 7, 8, 12, 17, 48, 97, 100, 255, 1000, 65535, 65536, 514229, 832040, 998244353, 1000000007, 1134903170, 1836311903, 2971215073, U32MAX - 1, U32MAX}
    b06 := Sweep14{t = t, m = load_adv(t, "tests/parity_native/packages/06_recursion_unbounded")}
    b05 := Sweep14{t = t, m = load_adv(t, "tests/parity_native/packages/05_recursion_bounded")}
    defer ir.destroy_module(b06.m)
    defer ir.destroy_module(b05.m)
    deep := 0
    for a in vals {
        for b in vals {
            g, steps := euclid14(a, b)
            sw14(&b06, fmt.tprintf("gcd_unbounded(%d,%d)", a, b), g, .None, "gcd_unbounded", vi(a), vi(b))
            // bound(32): more than 32 recursive calls exhaust it
            if steps > 32 {
                deep += 1
                sw14(&b05, fmt.tprintf("gcd_u32(%d,%d)", a, b), 0, .Bound_Exceeded, "gcd_u32", vi(a), vi(b))
            } else {
                sw14(&b05, fmt.tprintf("gcd_u32(%d,%d)", a, b), g, .None, "gcd_u32", vi(a), vi(b))
            }
        }
    }
    testing.expect(t, deep > 0, "the sweep includes pairs beyond the bound")
    // mutual recursion: n recursive calls, bound 16
    for n in i128(0) ..= 40 {
        if n <= 16 {
            sw14(&b05, fmt.tprintf("is_even_u16(%d)", n), n % 2 == 0 ? 1 : 0, .None, "is_even_u16", vi(n))
            sw14(&b05, fmt.tprintf("is_odd_u16(%d)", n), n % 2 == 1 ? 1 : 0, .None, "is_odd_u16", vi(n))
        } else {
            sw14(&b05, fmt.tprintf("is_even_u16(%d)", n), 0, .Bound_Exceeded, "is_even_u16", vi(n))
            sw14(&b05, fmt.tprintf("is_odd_u16(%d)", n), 0, .Bound_Exceeded, "is_odd_u16", vi(n))
        }
    }
}

@(test)
test_s14_sweep_loops_against_linear_models :: proc(t: ^testing.T) {
    m03 := Sweep14{t = t, m = load_adv(t, "tests/parity_native/packages/03_loop_static_range")}
    m04 := Sweep14{t = t, m = load_adv(t, "tests/parity_native/packages/04_loop_while_decreases")}
    defer ir.destroy_module(m03.m)
    defer ir.destroy_module(m04.m)
    rng := Rng{0x9E3779B97F4A7C15}
    for _ in 0 ..< 150 {
        xs: [8]i128
        for i in 0 ..< 8 {
            switch next(&rng) % 4 {
            case 0: xs[i] = 0
            case 1: xs[i] = U32MAX
            case: xs[i] = i128(next(&rng) % 16)
            }
        }
        th := i128(next(&rng) % 17)
        stop := i128(next(&rng) % 17)
        count, first, sum: i128 = 0, 8, 0
        for x in xs {
            if x > th {
                count += 1
            }
        }
        for x, i in xs {
            if x > th {
                first = i128(i)
                break
            }
        }
        for x in xs { // sum of the non-zero elements before the first one equal to stop
            if x == stop {
                break
            }
            if x != 0 {
                sum += x
            }
        }
        a := a8x14(xs)
        sw14(&m03, fmt.tprintf("count_above %v %d", xs, th), count, .None, "count_above", a, vi(th))
        sw14(&m03, fmt.tprintf("first_gt %v %d", xs, th), first, .None, "first_gt", a, vi(th))
        sw14(&m03, fmt.tprintf("sum_until %v %d", xs, stop), sum, .None, "sum_until", a, vi(stop))
    }
    // binary search over strictly increasing arrays: the index, or 8 when absent; strided sums of a[::s]
    for _ in 0 ..< 100 {
        xs: [8]i128
        acc := i128(next(&rng) % 5)
        for i in 0 ..< 8 {
            xs[i] = acc
            acc += 1 + i128(next(&rng) % 4)
        }
        a := a8x14(xs)
        for tg in i128(0) ..= xs[7] + 1 {
            want := i128(8)
            for x, i in xs {
                if x == tg {
                    want = i128(i)
                }
            }
            sw14(&m04, fmt.tprintf("bsearch_u32 %v %d", xs, tg), want, .None, "bsearch_u32", a, vi(tg))
        }
        for s in i128(1) ..= 12 {
            want: i128
            for i := i128(0); i < 8; i += s {
                want += xs[i]
            }
            sw14(&m04, fmt.tprintf("strided_sum %v %d", xs, s), want, .None, "strided_sum", a, vi(s))
        }
        sw14(&m04, "strided_sum step 0", 0, .Measure_Not_Decreasing, "strided_sum", a, vi(0))
    }
    // the tight bound (2 trips): a target needing more trips than 2 exhausts it
    a := a8x14({1, 3, 5, 7, 9, 11, 13, 15})
    for tg in i128(0) ..= 16 {
        trips, lo, hi, found := 0, 0, 8, -1
        xs := [8]i128{1, 3, 5, 7, 9, 11, 13, 15}
        for lo < hi {
            trips += 1
            mid := (lo + hi) / 2
            if xs[mid] == tg {
                found = mid
                break
            }
            if xs[mid] < tg {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        if trips > 2 {
            sw14(&m04, fmt.tprintf("bsearch_tight_bound %d", tg), 0, .Bound_Exceeded, "bsearch_tight_bound", a, vi(tg))
        } else {
            sw14(&m04, fmt.tprintf("bsearch_tight_bound %d", tg), found < 0 ? 8 : i128(found), .None, "bsearch_tight_bound", a, vi(tg))
        }
    }
}

@(test)
test_s14_sweep_arrays_and_generics :: proc(t: ^testing.T) {
    m01 := Sweep14{t = t, m = load_adv(t, "tests/parity_native/packages/01_fixed_arrays")}
    m02 := Sweep14{t = t, m = load_adv(t, "tests/parity_native/packages/02_slices")}
    m07 := Sweep14{t = t, m = load_adv(t, "tests/parity_native/packages/07_generics_monomorph")}
    defer ir.destroy_module(m01.m)
    defer ir.destroy_module(m02.m)
    defer ir.destroy_module(m07.m)
    cells := [2][3]i128{{1, -2, 3}, {100, 200, -300}}
    g := grid14(cells, {2, 0})
    for r in i128(0) ..< 4 {
        for c in i128(0) ..< 5 {
            if r < 2 && c < 3 {
                sw14(&m01, fmt.tprintf("grid_get(%d,%d)", r, c), cells[r][c], .None, "grid_get", g, vi(r), vi(c))
            } else {
                sw14(&m01, fmt.tprintf("grid_get(%d,%d)", r, c), 0, .Index_OOB, "grid_get", g, vi(r), vi(c))
            }
        }
    }
    data := [6]i128{5, 50, 7, 70, 9, 90}
    b := buf14(..data[:])
    for lo in i128(0) ..= 8 {
        for hi in i128(0) ..= 8 {
            if lo <= hi && hi <= 6 {
                want: i128
                for i in lo ..< hi {
                    want += data[i]
                }
                sw14(&m02, fmt.tprintf("window_sum[%d,%d)", lo, hi), want, .None, "window_sum", b, vi(lo), vi(hi))
            } else {
                sw14(&m02, fmt.tprintf("window_sum[%d,%d)", lo, hi), 0, .Slice_OOB, "window_sum", b, vi(lo), vi(hi))
            }
        }
    }
    // the clamp is monomorphised twice (u32, i16); both agree with min/max on the whole grid
    for x in ([?]i128{0, 1, 5, 10, 15, 20, 21, 4294967295}) {
        for lo in ([?]i128{0, 10}) {
            for hi in ([?]i128{10, 20}) {
                sw14(&m07, "clamp_u32", min(max(x, lo), hi), .None, "clamp_u32", vi(x), vi(lo), vi(hi))
            }
        }
    }
    for x in ([?]i128{-32768, -4, -3, 0, 3, 4, 32767}) {
        sw14(&m07, "clamp_i16", min(max(x, -3), 3), .None, "clamp_i16", vi(x), vi(-3), vi(3))
    }
    // totals: the i16 instance overflows exactly when the exact sum leaves i16, the u32 instance when it leaves u32
    vals := [?]i128{-30000, -1, 0, 1, 30000, 32767, 4000000000}
    for x in vals {
        for y in vals {
            for z in vals {
                exact := x + y + z
                if x >= -32768 && x <= 32767 && y >= -32768 && y <= 32767 && z >= -32768 && z <= 32767 {
                    prefix_ok := x + y >= -32768 && x + y <= 32767
                    if prefix_ok && exact >= -32768 && exact <= 32767 {
                        sw14(&m07, "total_i16", exact, .None, "total_i16", buf4_14(3, x, y, z))
                    } else if !prefix_ok || exact < -32768 || exact > 32767 {
                        sw14(&m07, "total_i16 overflow", 0, .Overflow, "total_i16", buf4_14(3, x, y, z))
                    }
                }
                if x >= 0 && y >= 0 && z >= 0 {
                    if exact <= U32MAX {
                        sw14(&m07, "total_u32", exact, .None, "total_u32", buf4_14(3, x, y, z, 0))
                    } else {
                        sw14(&m07, "total_u32 overflow", 0, .Overflow, "total_u32", buf4_14(3, x, y, z, 0))
                    }
                }
            }
        }
    }
}

// state-update procedures: compare the whole resulting state with a model for every argument in a small domain
@(test)
test_s14_sweep_borrow_procs_against_models :: proc(t: ^testing.T) {
    m08 := load_adv(t, "tests/parity_native/packages/08_borrows_disjoint")
    m09 := load_adv(t, "tests/parity_native/packages/09_borrowed_writeback")
    m10 := load_adv(t, "tests/parity_native/packages/10_ring_scheduler")
    defer ir.destroy_module(m08)
    defer ir.destroy_module(m09)
    defer ir.destroy_module(m10)
    cases := 0

    // 08: swap_guarded(i, j) for every i, j in 0..5; add_halves(mid) for mid 0..6
    for i in i128(0) ..< 6 {
        for j in i128(0) ..< 6 {
            st := pair_arr14(1, 2, 10, 20, 30, 40)
            model := [4]i128{10, 20, 30, 40}
            ret, f, ok := ir.call_proc_with(m08, "swap_guarded", &st, {vi(i), vi(j)}, CHK, context.temp_allocator)
            cases += 1
            testing.expect(t, ok, "swap_guarded refused")
            switch {
            case i == j:
                testing.expectf(t, f.kind == .None && ret.i == 0 && ir.values_equal(st, pair_arr14(1, 2, ..model[:])), "swap_guarded(%d,%d) is a no-op returning false", i, j)
            case i >= 4 || j >= 4:
                testing.expectf(t, f.kind == .Index_OOB && ir.values_equal(st, pair_arr14(1, 2, ..model[:])), "swap_guarded(%d,%d): %v", i, j, f.kind)
            case:
                model[i], model[j] = model[j], model[i]
                testing.expectf(t, f.kind == .None && ret.i == 1 && ir.values_equal(st, pair_arr14(1, 2, ..model[:])), "swap_guarded(%d,%d) swaps", i, j)
            }
        }
    }
    for mid in i128(0) ..< 7 {
        st := pair_arr14(1, 2, 10, 20, 30, 40)
        _, f, ok := ir.call_proc_with(m08, "add_halves", &st, {vi(mid)}, CHK, context.temp_allocator)
        cases += 1
        testing.expect(t, ok, "add_halves refused")
        xs := [4]i128{10, 20, 30, 40}
        if mid > 4 {
            testing.expectf(t, f.kind == .Slice_OOB && ir.values_equal(st, pair_arr14(1, 2, ..xs[:])), "add_halves(%d): %v", mid, f.kind)
        } else {
            // dst = xs[:mid] gets the elements of xs[mid:] added pairwise, as far as both reach
            for k in 0 ..< int(mid) {
                if int(mid) + k < 4 {
                    xs[k] += xs[int(mid) + k]
                }
            }
            testing.expectf(t, f.kind == .None && ir.values_equal(st, pair_arr14(1, 2, ..xs[:])), "add_halves(%d)", mid)
        }
    }

    // 09: bump_or_abort(i, lim) from the documented table, every i in 0..5 and several limits
    for i in i128(0) ..< 6 {
        for lim in ([?]i128{0, 1, 5, 6, 10, U32MAX}) {
            hits := [4]i128{5, 0, 9, 1}
            act := [4]bool{false, false, true, false}
            st := table14(slot14(5, false), slot14(0, false), slot14(9, true), slot14(1, false))
            ret, f, ok := ir.call_proc_with(m09, "bump_or_abort", &st, {vi(i), vi(lim)}, CHK, context.temp_allocator)
            cases += 1
            testing.expect(t, ok, "bump_or_abort refused")
            want_ret := false
            if i < 4 {
                hits[i] += 1
                if hits[i] <= lim {
                    act[i] = true
                    want_ret = true
                }
            }
            want := table14(slot14(hits[0], act[0]), slot14(hits[1], act[1]), slot14(hits[2], act[2]), slot14(hits[3], act[3]))
            if i >= 4 {
                testing.expectf(t, f.kind == .Index_OOB && ir.values_equal(st, want), "bump_or_abort(%d,%d): %v", i, lim, f.kind)
            } else {
                testing.expectf(t, f.kind == .None && (ret.i != 0) == want_ret && ir.values_equal(st, want), "bump_or_abort(%d,%d) write-back", i, lim)
            }
        }
    }

    // 10: sched_run(idx) on three admitted tasks, for several policies and every idx in 0..5
    rr := Run14{t = t, m = m10, lines = make([dynamic]string, context.temp_allocator), faults = make([dynamic]string, context.temp_allocator)}
    for pol in ([?][2]i128{{1, 1}, {2, 1}, {3, 1}, {2, 2}, {10, 3}, {1, 0}, {5, U32MAX}}) {
        for idx in i128(0) ..< 6 {
            s := fresh14(&rr)
            ret, f, ok := ir.call_proc_with(m10, "sched_run", &s, {policy14(pol[0], pol[1]), vi(idx)}, CHK, context.temp_allocator)
            cases += 1
            testing.expect(t, ok, "sched_run refused")
            runs := [3]i128{}
            act := [3]bool{true, true, true}
            ticks, active := i128(0), i128(3)
            want_ret := false
            overflow := false
            if idx >= 4 {
                testing.expectf(t, f.kind == .Index_OOB, "sched_run idx %d: %v", idx, f.kind)
                continue
            }
            if idx < 3 {
                runs[idx] = pol[1]
                if runs[idx] > U32MAX {
                    overflow = true
                } else if runs[idx] >= pol[0] {
                    act[idx] = false
                    active -= 1
                } else {
                    ticks += 1
                    want_ret = true
                }
            }
            if overflow {
                testing.expectf(t, f.kind == .Overflow, "sched_run overflow")
                continue
            }
            tasks := vstruct(varr(task14(1, 5, runs[0], act[0]), task14(2, 9, runs[1], act[1]), task14(3, 2, runs[2], act[2]), task14(0, 0, 0, false)), vi(3))
            want := vstruct(tasks, vi(ticks), vi(active))
            testing.expectf(t, f.kind == .None && (ret.i != 0) == want_ret && ir.values_equal(s, want), "sched_run(policy %v, idx %d) state", pol, idx)
        }
    }
    testing.expect(t, cases > 100, "the sweep covered the state procedures")
}

// every one of the ten native packages loads through the real frontend in the advanced fragment, with no diagnostic
@(test)
test_s14_all_ten_packages_load_and_leak_nothing :: proc(t: ^testing.T) {
    names := [?]string{"01_fixed_arrays", "02_slices", "03_loop_static_range", "04_loop_while_decreases", "05_recursion_bounded", "06_recursion_unbounded", "07_generics_monomorph", "08_borrows_disjoint", "09_borrowed_writeback", "10_ring_scheduler"}
    for n in names {
        m := ir.load_path(strings.concatenate({PKGS14, n}, context.temp_allocator), ADV)
        testing.expectf(t, ir.module_ok(m), "%s loads", n)
        testing.expectf(t, len(m.diags) == 0, "%s has no diagnostics", n)
        testing.expect(t, len(ir.module_to_json(m, context.temp_allocator)) > 100, "json")
        ir.destroy_module(m)
    }
}
