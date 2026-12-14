package adv_tests

// Regression tests for the Neon review findings R1, R2, R6, R7 and R8 (advanced frontend, borrow pass, evaluator).
// Every program exists twice: as source text for the IR frontend and as a native twin compiled into this package; the
// IR evaluator must agree with the natively compiled twin (see impl-plans/repair-frontend.md).
//
// Run with:
//   odin test ir/adv_tests -collection:raven=tests/parity_native -collection:advc=tests/adv_corpus \
//        -custom-attribute:raven_checked,raven_wrap -define:RAVEN_RUNTIME_CHECKS=true -test-name:...

import ir ".."
import "core:fmt"
import "core:slice"
import "core:testing"

// ---------------------------------------------------------------- native twins

NBox :: struct { x: u32 }
NHolder :: struct { arr: [2]u32 }
NState :: struct { box: NHolder }
NSArr :: struct { arr: [2]u32 }

nat_mut_scoped :: proc(xs: []u32) {
    p := &xs[0]
    p^ = 42
}
nat_caller1a :: proc(arr: [2]u32) -> u32 {
    a := arr
    nat_mut_scoped(a[:])
    return a[0]
}

nat_inc_box :: proc(s: ^NBox) {
    s.x += 1
}
nat_mut_via_state :: proc(xs: []NBox) {
    nat_inc_box(&xs[0])
}
nat_caller1b :: proc(arr: [2]NBox) -> u32 {
    a := arr
    nat_mut_via_state(a[:])
    return a[0].x
}

nat_bump77 :: proc(xs: []u32) {
    xs[0] = 77
}
nat_mut_nested :: proc(hs: []NHolder) {
    nat_bump77(hs[0].arr[:])
}
nat_caller1c :: proc(arr: [2]NHolder) -> u32 {
    a := arr
    nat_mut_nested(a[:])
    return a[0].arr[0]
}

nat_bump_ret :: proc(xs: []u32) -> u32 {
    xs[0] = 88
    return xs[0]
}
nat_update2 :: proc(s: ^NState) -> u32 {
    p := &s.box
    return nat_bump_ret(p.arr[:])
}

nat_bump_loop :: proc(xs: []u32) {
    xs[0] += 1
}
nat_loop_state :: proc(s: ^NSArr) {
    for i in u32(0) ..< u32(2) {
        nat_bump_loop(s.arr[:])
    }
}
nat_loop_local :: proc(arr: [2]u32) -> u32 {
    a := arr
    for i in u32(0) ..< u32(3) {
        nat_bump_loop(a[:])
    }
    return a[0]
}
nat_loop_nested :: proc(hs: []NHolder) {
    for i in u32(0) ..< u32(2) {
        nat_bump_loop(hs[0].arr[:])
    }
}
nat_loop_cond :: proc(arr: [2]u32) -> u32 {
    a := arr
    n: u32 = 0
    for nat_bump_cond(a[:]) {
        n += 1
    }
    return a[0] * 16 + n
}
nat_bump_cond :: proc(xs: []u32) -> bool {
    xs[0] += 1
    return xs[0] < 4
}

nat_big_div_wrap :: proc() -> u64 {
    a: u64 = 18446744073709551615
    i: u64 = 2
    for i > 0 {
        i -= 1
    }
    return i
}

// ---------------------------------------------------------------- helpers

R_SCOPED :: `package p
@(raven_checked)
mut_scoped :: proc(xs: []u32) {
    p := &xs[0]
    p^ = 42
}
@(raven_checked)
caller :: proc(arr: [2]u32) -> u32 {
    a := arr
    mut_scoped(a[:])
    return a[0]
}
`

R_SCOPED_ALIAS :: `package p
@(raven_checked)
mut_scoped :: proc(xs: []u32) {
    p := &xs[0]
    p^ = 42
}
@(raven_checked)
alias_bypass :: proc(xs: []u32, ys: []u32) -> u32 {
    mut_scoped(xs)
    return ys[0]
}
@(raven_checked)
run_alias :: proc(arr: [2]u32) -> u32 {
    a := arr
    return alias_bypass(a[:], a[:])
}
`

R_STATE_ELEM :: `package p
Box :: struct { x: u32 }
@(raven_checked)
inc_box :: proc(s: ^Box) {
    s.x += 1
}
@(raven_checked)
mut_via_state :: proc(xs: []Box) {
    inc_box(&xs[0])
}
@(raven_checked)
caller :: proc(arr: [2]Box) -> u32 {
    a := arr
    mut_via_state(a[:])
    return a[0].x
}
`

R_STATE_ELEM_ALIAS :: R_STATE_ELEM + `@(raven_checked)
alias_bypass :: proc(xs: []Box, ys: []Box) -> u32 {
    mut_via_state(xs)
    return ys[0].x
}
@(raven_checked)
run_alias :: proc(arr: [2]Box) -> u32 {
    a := arr
    return alias_bypass(a[:], a[:])
}
`

R_NESTED :: `package p
Holder :: struct { arr: [2]u32 }
@(raven_checked)
bump :: proc(xs: []u32) {
    xs[0] = 77
}
@(raven_checked)
mut_nested :: proc(hs: []Holder) {
    bump(hs[0].arr[:])
}
@(raven_checked)
caller :: proc(arr: [2]Holder) -> u32 {
    a := arr
    mut_nested(a[:])
    return a[0].arr[0]
}
`

R_NESTED_ALIAS :: R_NESTED + `@(raven_checked)
alias_bypass :: proc(xs: []Holder, ys: []Holder) -> u32 {
    mut_nested(xs)
    return ys[0].arr[0]
}
@(raven_checked)
run_alias :: proc(arr: [2]Holder) -> u32 {
    a := arr
    return alias_bypass(a[:], a[:])
}
`

R_RETURN :: `package p
Box :: struct { arr: [2]u32 }
State :: struct { box: Box }
@(raven_checked)
bump_ret :: proc(xs: []u32) -> u32 {
    xs[0] = 88
    return xs[0]
}
@(raven_checked)
update :: proc(s: ^State) -> u32 {
    p := &s.box
    return bump_ret(p.arr[:])
}
`

R_RANGE_CALL :: `package p
@(raven_checked)
bump_hi :: proc(xs: []u32) -> u32 {
    xs[0] += 1
    return 3
}
@(raven_checked)
caller :: proc(arr: [2]u32) -> u32 {
    a := arr
    sum: u32 = 0
    for i in u32(0) ..< bump_hi(a[:]) {
        sum += i
    }
    return a[0]
}
`

R_RANGE_PURE :: `package p
@(raven_checked)
hi_of :: proc(x: u32) -> u32 {
    return x + 1
}
@(raven_checked)
caller :: proc(n: u32) -> u32 {
    sum: u32 = 0
    for i in u32(0) ..< hi_of(n) {
        sum += i
    }
    return sum
}
`

R_LOOP :: `package p
import "raven:spec"
State :: struct { arr: [2]u32 }
Holder :: struct { arr: [2]u32 }
@(raven_checked)
bump :: proc(xs: []u32) {
    xs[0] += 1
}
@(raven_checked)
bump_cond :: proc(xs: []u32) -> bool {
    xs[0] += 1
    return xs[0] < 4
}
@(raven_checked)
loop_state :: proc(s: ^State) {
    for i in u32(0) ..< u32(2) {
        bump(s.arr[:])
    }
}
@(raven_checked)
loop_local :: proc(arr: [2]u32) -> u32 {
    a := arr
    for i in u32(0) ..< u32(3) {
        bump(a[:])
    }
    return a[0]
}
@(raven_checked)
loop_nested :: proc(hs: []Holder) {
    for i in u32(0) ..< u32(2) {
        bump(hs[0].arr[:])
    }
}
@(raven_checked)
loop_cond :: proc(arr: [2]u32) -> u32 {
    a := arr
    n: u32 = 0
    for bump_cond(a[:]) {
        spec.bound(8)
        n += 1
    }
    return a[0] * 16 + n
}
`

R_MEASURE :: `package p
import "raven:spec"
@(raven_checked)
big_div_wrap :: proc() -> u64 {
    a: u64 = 18446744073709551615
    i: u64 = 2
    for i > 0 {
        spec.decreases((a + a + i * 2) / 2)
        spec.bound(4)
        i -= 1
    }
    return i
}
`

rf_load :: proc(t: ^testing.T, src: string) -> ^ir.Module {
    m := ir.load_source("t.odin", src, ADV, context.temp_allocator)
    for d in m.diags {
        testing.expectf(t, false, "unexpected diagnostic: %s", ir.format_diagnostic(d))
    }
    return m
}

rf_codes :: proc(src: string) -> []string {
    m := ir.load_source("t.odin", src, ADV, context.temp_allocator)
    out := make([]string, len(m.diags), context.temp_allocator)
    for d, i in m.diags {
        out[i] = fmt.tprintf("%v", d.code)
    }
    return out
}

rf_call :: proc(t: ^testing.T, m: ^ir.Module, name: string, state: ^ir.Value, args: ..ir.Value) -> (i128, ir.Fault_Kind) {
    ret, f, ok := ir.call_proc(m, name, state, args, context.temp_allocator)
    testing.expectf(t, ok, "call of %s was refused", name)
    return ret.i, f.kind
}

rf_mode :: proc(m: ^ir.Module, proc_name: string, i: int) -> ir.Param_Mode {
    p := ir.find_proc(m, proc_name)
    return p.param_modes[i]
}

// ---------------------------------------------------------------- R1

@(test)
test_r1_scoped_borrow_of_slice_element :: proc(t: ^testing.T) {
    m := rf_load(t, R_SCOPED)
    testing.expect_value(t, rf_mode(m, "mut_scoped", 0), ir.Param_Mode.Mut_Slice)
    got, f := rf_call(t, m, "caller", nil, varr(vi(1), vi(2)))
    testing.expect_value(t, f, ir.Fault_Kind.None)
    testing.expect_value(t, got, i128(nat_caller1a({1, 2})))
    testing.expect_value(t, got, i128(42))
    // overlapping views of one array are now rejected: the first one is written through
    testing.expect(t, slice.contains(rf_codes(R_SCOPED_ALIAS), "E_ALIAS_OVERLAP"), "alias of a scoped slice-element write accepted")
}

@(test)
test_r1_borrow_call_state_on_slice_element :: proc(t: ^testing.T) {
    m := rf_load(t, R_STATE_ELEM)
    testing.expect_value(t, rf_mode(m, "mut_via_state", 0), ir.Param_Mode.Mut_Slice)
    got, f := rf_call(t, m, "caller", nil, varr(vstruct(vi(1)), vstruct(vi(5))))
    testing.expect_value(t, f, ir.Fault_Kind.None)
    testing.expect_value(t, got, i128(nat_caller1b({{1}, {5}})))
    testing.expect_value(t, got, i128(2))
    testing.expect(t, slice.contains(rf_codes(R_STATE_ELEM_ALIAS), "E_ALIAS_OVERLAP"), "alias of a borrow-call write accepted")
}

@(test)
test_r1_nested_field_path_through_slice :: proc(t: ^testing.T) {
    m := rf_load(t, R_NESTED)
    testing.expect_value(t, rf_mode(m, "mut_nested", 0), ir.Param_Mode.Mut_Slice)
    got, f := rf_call(t, m, "caller", nil, varr(vstruct(varr(vi(1), vi(2))), vstruct(varr(vi(3), vi(4)))))
    testing.expect_value(t, f, ir.Fault_Kind.None)
    testing.expect_value(t, got, i128(nat_caller1c({{{1, 2}}, {{3, 4}}})))
    testing.expect_value(t, got, i128(77))
    testing.expect(t, slice.contains(rf_codes(R_NESTED_ALIAS), "E_ALIAS_OVERLAP"), "alias of a nested slice write accepted")
}

// ---------------------------------------------------------------- R2

@(test)
test_r2_return_value_evaluated_before_writeback :: proc(t: ^testing.T) {
    m := rf_load(t, R_RETURN)
    st := vstruct(vstruct(varr(vi(1), vi(2))))
    got, f := rf_call(t, m, "update", &st, )
    testing.expect_value(t, f, ir.Fault_Kind.None)
    ns := NState{{{1, 2}}}
    want := nat_update2(&ns)
    testing.expect_value(t, got, i128(want))
    testing.expect_value(t, got, i128(88))
    // the state carries the write of the callee
    testing.expect_value(t, st.fields[0].fields[0].elems[0].i, i128(ns.box.arr[0]))
    testing.expect_value(t, st.fields[0].fields[0].elems[0].i, i128(88))
    testing.expect_value(t, st.fields[0].fields[0].elems[1].i, i128(2))
}

// ---------------------------------------------------------------- R6

@(test)
test_r6_range_bound_call_with_slice_argument_rejected :: proc(t: ^testing.T) {
    testing.expect(t, slice.contains(rf_codes(R_RANGE_CALL), "E_LOOP"), "range bound with a slice-mutating call accepted")
}

@(test)
test_r6_range_bound_pure_call_still_accepted :: proc(t: ^testing.T) {
    m := rf_load(t, R_RANGE_PURE)
    got, f := rf_call(t, m, "caller", nil, vi(4))
    testing.expect_value(t, f, ir.Fault_Kind.None)
    testing.expect_value(t, got, i128(10))
}

// ---------------------------------------------------------------- R7

rf_loop :: proc(m: ^ir.Module, proc_name: string) -> ^ir.For_Loop_Stmt {
    p := ir.find_proc(m, proc_name)
    for s in p.body {
        if lp, ok := &s.node.(ir.For_Loop_Stmt); ok {
            return lp
        }
    }
    return nil
}

@(test)
test_r7_loop_writing_state_through_slice_view :: proc(t: ^testing.T) {
    m := rf_load(t, R_LOOP)
    lp := rf_loop(m, "loop_state")
    testing.expect(t, lp != nil && lp.mutates_state, "state write through a slice view in a loop not detected")
    st := vstruct(varr(vi(5), vi(6)))
    _, f := rf_call(t, m, "loop_state", &st)
    testing.expect_value(t, f, ir.Fault_Kind.None)
    ns := NSArr{{5, 6}}
    nat_loop_state(&ns)
    testing.expect_value(t, st.fields[0].elems[0].i, i128(ns.arr[0]))
    testing.expect_value(t, st.fields[0].elems[0].i, i128(7))
}

@(test)
test_r7_loop_writing_local_array_through_slice_view :: proc(t: ^testing.T) {
    m := rf_load(t, R_LOOP)
    p := ir.find_proc(m, "loop_local")
    lp := rf_loop(m, "loop_local")
    ok := false
    for id in lp.state_locals {
        if p.locals[id].name == "a" {
            ok = true
        }
    }
    testing.expect(t, ok, "local array written through a slice view is not loop state")
    got, f := rf_call(t, m, "loop_local", nil, varr(vi(1), vi(2)))
    testing.expect_value(t, f, ir.Fault_Kind.None)
    testing.expect_value(t, got, i128(nat_loop_local({1, 2})))
}

@(test)
test_r7_loop_writing_slice_param_part :: proc(t: ^testing.T) {
    m := rf_load(t, R_LOOP)
    lp := rf_loop(m, "loop_nested")
    testing.expect(t, lp != nil && len(lp.mut_borrows) == 1 && lp.mut_borrows[0] == 0, "nested slice view write in a loop not detected")
    hs := varr(vstruct(varr(vi(1), vi(2))), vstruct(varr(vi(3), vi(4))))
    _, outs, f, ok := ir.call_proc_borrows(m, "loop_nested", nil, {ir.value_slice(hs.elems[:])}, {}, context.temp_allocator)
    testing.expect(t, ok, "call refused")
    testing.expect_value(t, f.kind, ir.Fault_Kind.None)
    _ = outs
    nh := [2]NHolder{{{1, 2}}, {{3, 4}}}
    nat_loop_nested(nh[:])
    testing.expect_value(t, hs.elems[0].fields[0].elems[0].i, i128(nh[0].arr[0]))
    testing.expect_value(t, hs.elems[0].fields[0].elems[0].i, i128(3))
}

@(test)
test_r7_loop_condition_mutating_call :: proc(t: ^testing.T) {
    m := rf_load(t, R_LOOP)
    p := ir.find_proc(m, "loop_cond")
    lp := rf_loop(m, "loop_cond")
    ok := false
    for id in lp.state_locals {
        if p.locals[id].name == "a" {
            ok = true
        }
    }
    testing.expect(t, ok, "local array written by the loop condition is not loop state")
    got, f := rf_call(t, m, "loop_cond", nil, varr(vi(0), vi(2)))
    testing.expect_value(t, f, ir.Fault_Kind.None)
    testing.expect_value(t, got, i128(nat_loop_cond({0, 2})))
}

// ---------------------------------------------------------------- R8

@(test)
test_r8_exact_division_in_measure :: proc(t: ^testing.T) {
    m := rf_load(t, R_MEASURE)
    got, f := rf_call(t, m, "big_div_wrap", nil)
    testing.expect_value(t, f, ir.Fault_Kind.None)
    testing.expect_value(t, got, i128(nat_big_div_wrap()))
}
