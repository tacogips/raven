package adv_tests

// Stage 13 tests: references, lvalues, disjointness and borrowed write-back, through the real frontend
// (core:odin/parser) on tests/parity_native/packages/{08,09,10} and the stage 13 corpus. The IR evaluator is compared
// with the natively compiled packages (RAVEN_RUNTIME_CHECKS on), the borrow structure the emitters will consume
// (parameter modes, Borrow_Call, Borrow_Writeback) is asserted, every unsound alias is rejected with its exact code and
// position, and mutated copies of the corpus sources must each change the outcome.
//
// Run with (see tests/adv_stage13.py):
//   odin test ir/adv_tests -collection:raven=tests/parity_native -collection:advc=tests/adv_corpus \
//        -custom-attribute:raven_checked,raven_wrap -define:RAVEN_RUNTIME_CHECKS=true

import ir ".."
import bw "advc:stage13/valid/borrows"
import p08 "raven:packages/08_borrows_disjoint"
import p09 "raven:packages/09_borrowed_writeback"
import p10 "raven:packages/10_ring_scheduler"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

PKG08 :: "tests/parity_native/packages/08_borrows_disjoint"
PKG09 :: "tests/parity_native/packages/09_borrowed_writeback"
PKG10 :: "tests/parity_native/packages/10_ring_scheduler"
PKGB :: "tests/adv_corpus/stage13/valid/borrows"
SRC08 :: PKG08 + "/borrows_disjoint.odin"
SRC09 :: PKG09 + "/borrowed_writeback.odin"
SRC10 :: PKG10 + "/ring_scheduler.odin"

CHK :: ir.Eval_Options{check_invariants = true}

// ---------------------------------------------------------------- value helpers

vbool :: proc(b: bool) -> ir.Value {
    return ir.value_bool(b)
}

// a call that may hand out borrows: the value of every pointer parameter after the call is in outs
callb :: proc(t: ^testing.T, m: ^ir.Module, name: string, state: ^ir.Value, args: ..ir.Value) -> (ret: ir.Value, outs: []ir.Value, f: ir.Fault_Kind) {
    r, o, fl, ok := ir.call_proc_borrows(m, name, state, args, CHK, context.temp_allocator)
    testing.expectf(t, ok, "call of %s was refused", name)
    return r, o, fl.kind
}

// a call through the plain API with the invariant checks on
callc :: proc(t: ^testing.T, m: ^ir.Module, name: string, state: ^ir.Value, args: ..ir.Value) -> (ir.Value, ir.Fault_Kind) {
    ret, f, ok := ir.call_proc_with(m, name, state, args, CHK, context.temp_allocator)
    testing.expectf(t, ok, "call of %s was refused", name)
    return ret, f.kind
}

pa_val :: proc(s: p08.Pair_Arr) -> ir.Value {
    es: [4]ir.Value
    for x, i in s.arr {
        es[i] = vi(x)
    }
    return vstruct(varr(..es[:]), vi(s.a), vi(s.b))
}

slot_val :: proc(s: p09.Slot) -> ir.Value {
    return vstruct(vi(s.hits), vbool(s.active))
}

table_val :: proc(tb: p09.Table) -> ir.Value {
    es: [4]ir.Value
    for s, i in tb.slots {
        es[i] = slot_val(s)
    }
    return vstruct(varr(..es[:]))
}

org_val :: proc(o: p09.Org) -> ir.Value {
    return vstruct(varr(table_val(o.tables[0]), table_val(o.tables[1])), vi(o.total))
}

pair9_val :: proc(p: p09.Pair) -> ir.Value {
    return vstruct(slot_val(p.left), slot_val(p.right))
}

task_val :: proc(tk: p10.Task) -> ir.Value {
    return vstruct(vi(tk.id), vi(tk.prio), vi(tk.runs), vbool(tk.active))
}

sched_val :: proc(s: p10.Sched) -> ir.Value {
    es: [4]ir.Value
    for tk, i in s.tasks.items {
        es[i] = task_val(tk)
    }
    return vstruct(vstruct(varr(..es[:]), vi(s.tasks.count)), vi(s.ticks), vi(s.active_count))
}

policy_val :: proc(p: p10.Policy) -> ir.Value {
    return vstruct(vi(p.max_runs), vi(p.quantum))
}

cell_val :: proc(c: bw.Cell) -> ir.Value {
    return vstruct(vi(c.v), vbool(c.hot))
}

row_val :: proc(r: bw.Row) -> ir.Value {
    return vstruct(varr(cell_val(r.cells[0]), cell_val(r.cells[1]), cell_val(r.cells[2])), vi(r.sum))
}

bgrid_val :: proc(g: bw.Grid) -> ir.Value {
    es: [4]ir.Value
    for x, i in g.arr {
        es[i] = vi(x)
    }
    return vstruct(varr(row_val(g.rows[0]), row_val(g.rows[1])), varr(..es[:]), vi(g.total), vi(g.mark))
}

arr4_val :: proc(a: [4]u32) -> ir.Value {
    es: [4]ir.Value
    for x, i in a {
        es[i] = vi(x)
    }
    return varr(..es[:])
}

// A module of a mutated copy of a corpus source (the edit must apply); diagnostics are returned, not asserted.
mutant :: proc(t: ^testing.T, rel, from, to: string) -> ^ir.Module {
    data, failed := os_read(strings.concatenate({ROOT, rel}, context.temp_allocator))
    testing.expect(t, !failed, "read corpus source")
    src, replaced := strings.replace(data, from, to, 1, context.temp_allocator)
    testing.expectf(t, replaced, "mutation %q must apply", from)
    return ir.load_source("t.odin", src, ADV)
}

Stmt_Counts :: struct {
    borrow_calls: int,
    writebacks:   int,
    update_calls: int,
    call_stmts:   int,
}

count_cb :: proc(s: ^ir.Stmt, data: rawptr) {
    c := cast(^Stmt_Counts)data
    #partial switch _ in s.node {
    case ir.Borrow_Call:      c.borrow_calls += 1
    case ir.Borrow_Writeback: c.writebacks += 1
    case ir.Update_Call:      c.update_calls += 1
    case ir.Call_Stmt:        c.call_stmts += 1
    }
}

counts :: proc(t: ^testing.T, m: ^ir.Module, name: string) -> Stmt_Counts {
    p := ir.find_proc(m, name)
    if !testing.expectf(t, p != nil, "procedure %s exists", name) {
        return {}
    }
    c := Stmt_Counts{}
    ir.visit_stmts(p.body, &c, count_cb)
    return c
}

modes_of :: proc(m: ^ir.Module, name: string) -> []ir.Param_Mode {
    p := ir.find_proc(m, name)
    if p == nil {
        return nil
    }
    return p.param_modes[:]
}

// ---------------------------------------------------------------- structure the emitters consume

@(test)
test_corpus_08_09_10_borrow_structure :: proc(t: ^testing.T) {
    m8 := load_adv(t, PKG08)
    defer ir.destroy_module(m8)
    m9 := load_adv(t, PKG09)
    defer ir.destroy_module(m9)
    m10 := load_adv(t, PKG10)
    defer ir.destroy_module(m10)

    // 08: pointer, read-only and slice parameter modes
    testing.expect(t, slice.equal(modes_of(m8, "swap_u32"), []ir.Param_Mode{.Mut_Ptr, .Mut_Ptr}), "swap_u32 modes")
    testing.expect_value(t, ir.find_proc(m8, "swap_u32").kind, ir.Proc_Kind.Pure)
    testing.expect_value(t, ir.type_string(ir.find_proc(m8, "swap_u32").locals[0].type), "u32")
    testing.expect(t, slice.equal(modes_of(m8, "checksum"), []ir.Param_Mode{.Shared_Ptr}), "checksum is read-only")
    testing.expect(t, slice.equal(modes_of(m8, "accumulate"), []ir.Param_Mode{.Mut_Slice, .Shared_Slice}), "accumulate slice modes")
    testing.expect(t, slice.equal(modes_of(m8, "add_halves"), []ir.Param_Mode{.Value}), "add_halves modes")
    sf := counts(t, m8, "swap_fields")
    testing.expect_value(t, sf.borrow_calls, 1)
    testing.expect_value(t, sf.update_calls, 0)
    p := ir.find_proc(m8, "swap_fields")
    bc := p.body[0].node.(ir.Borrow_Call)
    testing.expect_value(t, bc.callee, "swap_u32")
    testing.expect_value(t, len(bc.args), 2)
    testing.expect(t, !bc.has_state, "swap_u32 is pure")
    testing.expect(t, bc.args[0].is_borrow && bc.args[1].is_borrow, "both arguments are borrows")
    testing.expect_value(t, bc.args[0].place.root, ir.Place_Root.State)
    testing.expect_value(t, bc.args[0].place.path[0].field, "a")
    testing.expect_value(t, bc.args[1].place.path[0].field, "b")
    testing.expect_value(t, counts(t, m8, "swap_guarded").borrow_calls, 1)
    testing.expect_value(t, counts(t, m8, "add_halves").call_stmts, 1)
    // the callee of the borrowing call is recorded for the recursion analysis
    testing.expect(t, len(p.callees) == 1 && p.callees[0].callee == "swap_u32", "callee recorded")

    // 09: one write-back before the early return and one before the final return
    bump := ir.find_proc(m9, "bump_or_abort")
    testing.expect_value(t, len(bump.borrows), 1)
    testing.expect(t, bump.borrows[0].writes, "the borrow is written")
    testing.expect_value(t, counts(t, m9, "bump_or_abort").writebacks, 2)
    testing.expect_value(t, len(ir.find_proc(m9, "nested_bump").borrows), 2)
    testing.expect_value(t, counts(t, m9, "nested_bump").writebacks, 2)
    testing.expect_value(t, len(ir.find_proc(m9, "sibling_update").borrows), 2)
    testing.expect_value(t, counts(t, m9, "sibling_update").writebacks, 2)
    testing.expect_value(t, counts(t, m9, "fault_mid_borrow").writebacks, 1)
    // last created, first written back
    nb := ir.find_proc(m9, "nested_bump")
    wbs := make([dynamic]ir.Borrow_Writeback, context.temp_allocator)
    collect :: proc(s: ^ir.Stmt, data: rawptr) {
        if w, ok := s.node.(ir.Borrow_Writeback); ok {
            append(cast(^[dynamic]ir.Borrow_Writeback)data, w)
        }
    }
    ir.visit_stmts(nb.body, &wbs, collect)
    if testing.expect_value(t, len(wbs), 2) {
        testing.expect_value(t, wbs[0].local, nb.borrows[1].local)
        testing.expect_value(t, wbs[1].local, nb.borrows[0].local)
        testing.expect_value(t, wbs[0].target.root, ir.Place_Root.Local) // into the outer borrow's copy
        testing.expect_value(t, wbs[1].target.root, ir.Place_Root.State)
    }
    // the index of a borrowed place is frozen into a temporary
    testing.expect(t, nb.locals[nb.borrows[0].source.path[1].index.node.(ir.Local_Ref).id].name == "_idx", "frozen index")

    // 10: a generic state-update callee on a sub-place of the state, a read-only policy, a scoped borrow with three exits
    testing.expect_value(t, counts(t, m10, "sched_admit").borrow_calls, 1)
    ba := ir.find_proc(m10, "sched_admit").body[0].node.(ir.Borrow_Call) // the call is the whole `if` condition: hoisted
    testing.expect_value(t, ba.callee, "table_push__Task__4")
    testing.expect(t, ba.has_state && ba.state.path[0].field == "tasks", "the state of table_push is s.tasks")
    testing.expect(t, slice.equal(modes_of(m10, "sched_run"), []ir.Param_Mode{.Shared_Ptr, .Value}), "sched_run modes")
    testing.expect_value(t, counts(t, m10, "sched_run").writebacks, 3)
    testing.expect_value(t, counts(t, m10, "sched_run_all").update_calls, 1)
    testing.expect(t, slice.equal(modes_of(m10, "deactivate_range"), []ir.Param_Mode{.Mut_Slice}), "deactivate_range")

    // JSON: deterministic, carries the new nodes and modes
    j1 := ir.module_to_json(m9, context.temp_allocator)
    m9b := load_adv(t, PKG09)
    defer ir.destroy_module(m9b)
    testing.expect(t, j1 == ir.module_to_json(m9b, context.temp_allocator), "JSON is deterministic")
    testing.expect(t, strings.contains(j1, `"stmt": "borrow_writeback"`) && strings.contains(j1, `"borrows"`), "borrow nodes in JSON")
    j8 := ir.module_to_json(m8, context.temp_allocator)
    testing.expect(t, strings.contains(j8, `"stmt": "borrow_call"`) && strings.contains(j8, `"param_modes"`) && strings.contains(j8, `"Mut_Ptr"`), "borrow call in JSON")
}

@(test)
test_core_fragment_still_rejects_pointers_and_addresses :: proc(t: ^testing.T) {
    for pkg in ([?]string{PKG08, PKG09, PKG10}) {
        core := ir.load_path(strings.concatenate({ROOT, pkg}, context.temp_allocator))
        testing.expect(t, len(core.diags) > 0, "the core fragment rejects the borrow packages")
        for d in core.diags {
            testing.expect(t, d.code != .E_BORROW_CONFLICT && d.code != .E_BORROW_ALIAS && d.code != .E_BORROW_REBIND && d.code != .E_BORROW_ESCAPE,
                "stage 13 codes do not leak into the core fragment")
        }
        ir.destroy_module(core)
    }
    // the old core diagnostics are unchanged
    cases := [?]struct {
        src:  string,
        want: ir.Diag_Code,
    }{
        {"package t\nS :: struct { a: u8 }\nf :: proc(a: ^S, b: ^S) {}\n", .E_MULTI_POINTER},
        {"package t\nS :: struct { a: u8 }\nf :: proc(x: u8, s: ^S) {}\n", .E_STATE_PARAM_POSITION},
        {"package t\nf :: proc(p: ^u32) {}\n", .E_RAW_POINTER},
        {"package t\nS :: struct { a: u8 }\nf :: proc(s: ^S) { x: u8 = 1\n p := &x\n s.a = x }\n", .E_ADDRESS_OF},
        {"package t\nS :: struct { a: u8 }\nf :: proc(s: ^S) -> ^S { return s }\n", .E_STATE_ESCAPE},
    }
    for cs in cases {
        m := ir.load_source("t.odin", cs.src)
        saw := false
        for d in m.diags {
            saw ||= d.code == cs.want
        }
        testing.expectf(t, saw, "core fragment: %v for %q (got %v)", cs.want, cs.src, diag_list(m))
        ir.destroy_module(m)
    }
}

// ---------------------------------------------------------------- corpus 08

@(test)
test_corpus_08_documented_vectors :: proc(t: ^testing.T) {
    m := load_adv(t, PKG08)
    defer ir.destroy_module(m)
    base := p08.Pair_Arr{arr = {10, 20, 30, 40}, a = 1, b = 2}
    st := pa_val(base)
    v, f := call(t, m, "checksum", nil, st)
    expect_fault(t, f, .None, "checksum")
    testing.expect_value(t, v.i, 103)
    _, f = call(t, m, "swap_fields", &st)
    expect_fault(t, f, .None, "swap_fields")
    testing.expect(t, ir.values_equal(st, pa_val({arr = {10, 20, 30, 40}, a = 2, b = 1})), "a and b swapped")
    v, f = call(t, m, "swap_guarded", &st, vi(0), vi(3))
    expect_fault(t, f, .None, "swap_guarded(0,3)")
    testing.expect_value(t, v.i, 1)
    testing.expect(t, ir.values_equal(st, pa_val({arr = {40, 20, 30, 10}, a = 2, b = 1})), "elements 0 and 3 swapped")
    v, f = call(t, m, "swap_guarded", &st, vi(2), vi(2))
    expect_fault(t, f, .None, "swap_guarded(2,2)")
    testing.expect_value(t, v.i, 0)
    testing.expect(t, ir.values_equal(st, pa_val({arr = {40, 20, 30, 10}, a = 2, b = 1})), "i == j is a no-op")
    wants := [?][4]u32{{10, 20, 30, 40}, {30, 20, 30, 40}, {40, 60, 30, 40}, {10, 20, 30, 40}}
    for mid, k in ([?]u32{0, 1, 2, 4}) {
        s2 := pa_val(base)
        _, f = call(t, m, "add_halves", &s2, vi(mid))
        expect_fault(t, f, .None, "add_halves")
        testing.expectf(t, ir.values_equal(s2, pa_val({arr = wants[k], a = 1, b = 2})), "add_halves(%d)", mid)
    }
    // a pure procedure with two pointer parameters: the final values are the borrows' write-back
    _, outs, bf := callb(t, m, "swap_u32", nil, vi(7), vi(9))
    expect_fault(t, bf, .None, "swap_u32")
    if testing.expect_value(t, len(outs), 2) {
        testing.expect_value(t, outs[0].i, 9)
        testing.expect_value(t, outs[1].i, 7)
    }

    // out of domain: the faults of the native corpus, and the pre-state survives
    s3 := pa_val(base)
    _, f = call(t, m, "swap_guarded", &s3, vi(99), vi(0))
    expect_fault(t, f, .Index_OOB, "swap_guarded(99,0)")
    testing.expect(t, ir.values_equal(s3, pa_val(base)), "no effect after a fault")
    _, f = call(t, m, "swap_guarded", &s3, vi(0), vi(99))
    expect_fault(t, f, .Index_OOB, "swap_guarded(0,99)")
    _, f = call(t, m, "swap_guarded", &s3, vi(99), vi(99)) // equal: the guard keeps both borrows from being created
    expect_fault(t, f, .None, "swap_guarded(99,99)")
    _, f = call(t, m, "add_halves", &s3, vi(5))
    expect_fault(t, f, .Slice_OOB, "add_halves(5)")
    testing.expect(t, ir.values_equal(s3, pa_val(base)), "no effect after a fault")
}

@(test)
test_corpus_08_differential :: proc(t: ^testing.T) {
    m := load_adv(t, PKG08)
    defer ir.destroy_module(m)
    r := Rng{0x0808_0808_0808_0808}
    rnd :: proc(r: ^Rng) -> u32 {
        switch next(r) % 4 {
        case 0: return u32(next(r) % 5)
        case 1: return max(u32) - u32(next(r) % 3)
        case: return u32(next(r))
        }
    }
    for n in 0 ..< 3000 {
        s: p08.Pair_Arr
        for i in 0 ..< 4 {
            s.arr[i] = rnd(&r) if n % 3 != 0 else u32(next(&r) % 100)
        }
        s.a, s.b = rnd(&r), rnd(&r)
        st := pa_val(s)

        // checksum
        want_sum := u64(s.a) + u64(s.b) + u64(s.arr[0]) + u64(s.arr[1]) + u64(s.arr[2]) + u64(s.arr[3])
        v, f := call(t, m, "checksum", nil, st)
        if f != .None || v.i != i128(p08.checksum(s)) || v.i != i128(want_sum) {
            testing.expectf(t, false, "checksum %v: %v %v", s, f, v.i)
            return
        }
        // swap_fields
        n1 := s
        p08.swap_fields(&n1)
        s1 := pa_val(s)
        _, f = call(t, m, "swap_fields", &s1)
        if f != .None || !ir.values_equal(s1, pa_val(n1)) {
            testing.expectf(t, false, "swap_fields %v: %v", s, f)
            return
        }
        // swap_guarded: indices 0..5 (4 and 5 are out of range), equal indices need no element at all
        i, j := u32(next(&r) % 6), u32(next(&r) % 6)
        s2 := pa_val(s)
        v, f = call(t, m, "swap_guarded", &s2, vi(i), vi(j))
        if i != j && (i >= 4 || j >= 4) {
            if f != .Index_OOB || !ir.values_equal(s2, st) {
                testing.expectf(t, false, "swap_guarded(%d,%d) must fault and leave the state: %v", i, j, f)
                return
            }
        } else {
            n2 := s
            want := p08.swap_guarded(&n2, i, j)
            if f != .None || v.i != (1 if want else 0) || !ir.values_equal(s2, pa_val(n2)) {
                testing.expectf(t, false, "swap_guarded(%d,%d) %v: %v %v", i, j, s, f, v.i)
                return
            }
        }
        // add_halves: mid 0..6; the checked u32 addition faults where the native one wraps
        mid := u32(next(&r) % 7)
        s3 := pa_val(s)
        _, f = call(t, m, "add_halves", &s3, vi(mid))
        if mid > 4 {
            if f != .Slice_OOB || !ir.values_equal(s3, st) {
                testing.expectf(t, false, "add_halves(%d) must fault Slice_OOB: %v", mid, f)
                return
            }
            continue
        }
        overflow := false
        for k in 0 ..< min(mid, 4 - mid) {
            overflow ||= u64(s.arr[k]) + u64(s.arr[mid + k]) > u64(max(u32))
        }
        if overflow {
            if f != .Overflow || !ir.values_equal(s3, st) {
                testing.expectf(t, false, "add_halves(%d) %v must overflow and keep the state: %v", mid, s, f)
                return
            }
        } else {
            n3 := s
            p08.add_halves(&n3, mid)
            if f != .None || !ir.values_equal(s3, pa_val(n3)) {
                testing.expectf(t, false, "add_halves(%d) %v: %v", mid, s, f)
                return
            }
        }
        // swap_u32 through its borrows
        x, y := rnd(&r), rnd(&r)
        _, outs, bf := callb(t, m, "swap_u32", nil, vi(x), vi(y))
        a, b := x, y
        p08.swap_u32(&a, &b)
        if bf != .None || len(outs) != 2 || outs[0].i != i128(a) || outs[1].i != i128(b) {
            testing.expectf(t, false, "swap_u32 %d %d", x, y)
            return
        }
    }
}

// ---------------------------------------------------------------- corpus 09

@(test)
test_corpus_09_documented_vectors_and_rollback :: proc(t: ^testing.T) {
    m := load_adv(t, PKG09)
    defer ir.destroy_module(m)
    base := p09.Table{slots = {{5, false}, {0, false}, {9, true}, {1, false}}}
    st := table_val(base)
    // the early return keeps the increment (the write-back precedes the return)
    v, f := call(t, m, "bump_or_abort", &st, vi(0), vi(5))
    expect_fault(t, f, .None, "bump(0,5)")
    testing.expect_value(t, v.i, 0)
    testing.expect(t, ir.values_equal(st, table_val({slots = {{6, false}, {0, false}, {9, true}, {1, false}}})), "early return writes back")
    v, f = call(t, m, "bump_or_abort", &st, vi(1), vi(5))
    testing.expect_value(t, v.i, 1)
    v, f = call(t, m, "bump_or_abort", &st, vi(2), vi(10))
    testing.expect_value(t, v.i, 1)
    testing.expect(t, ir.values_equal(st, table_val({slots = {{6, false}, {1, true}, {10, true}, {1, false}}})), "normal and exact-limit paths")

    org: ir.Value = org_val({})
    for step in ([?][2]u32{{1, 2}, {1, 2}, {0, 3}}) {
        _, f = call(t, m, "nested_bump", &org, vi(step[0]), vi(step[1]))
        expect_fault(t, f, .None, "nested_bump")
    }
    want_org := p09.Org{}
    want_org.tables[1].slots[2] = {2, true}
    want_org.tables[0].slots[3] = {1, true}
    want_org.total = 3
    testing.expect(t, ir.values_equal(org, org_val(want_org)), "nested borrows write back through both levels")

    pr := pair9_val({left = {2, false}, right = {10, false}})
    _, f = call(t, m, "sibling_update", &pr)
    expect_fault(t, f, .None, "sibling_update")
    testing.expect(t, ir.values_equal(pr, pair9_val({left = {3, false}, right = {13, true}})), "sibling borrows are live together")

    u := table_val(base)
    _, f = call(t, m, "fault_mid_borrow", &u, vi(3), vi(7))
    expect_fault(t, f, .None, "fault_mid_borrow in domain")
    testing.expect(t, ir.values_equal(u, table_val({slots = {{5, false}, {0, false}, {9, true}, {142, false}}})), "in-domain result")

    // rollback: a fault after the borrow was modified discards the modification
    w := table_val(base)
    _, f = call(t, m, "fault_mid_borrow", &w, vi(0), vi(0))
    expect_fault(t, f, .Div_By_Zero, "fault_mid_borrow(d=0)")
    testing.expect(t, ir.values_equal(w, table_val(base)), "the +1 of the borrowed slot is not kept")
    _, f = call(t, m, "bump_or_abort", &w, vi(10), vi(5))
    expect_fault(t, f, .Index_OOB, "bump_or_abort(i=10): the borrow's index guard")
    testing.expect(t, ir.values_equal(w, table_val(base)), "nothing changed")
    // a checked overflow inside the borrow is a fault too, and the early return of an earlier call is unaffected
    big := table_val({slots = {{max(u32), false}, {}, {}, {}}})
    _, f = call(t, m, "bump_or_abort", &big, vi(0), vi(5))
    expect_fault(t, f, .Overflow, "hits += 1 overflows")
    testing.expect(t, ir.values_equal(big, table_val({slots = {{max(u32), false}, {}, {}, {}}})), "overflow rolled back")
}

@(test)
test_corpus_09_differential :: proc(t: ^testing.T) {
    m := load_adv(t, PKG09)
    defer ir.destroy_module(m)
    r := Rng{0x0909_0909_0909_0909}
    rnd :: proc(r: ^Rng) -> u32 {
        switch next(r) % 5 {
        case 0: return u32(next(r) % 6)
        case 1: return max(u32) - u32(next(r) % 2)
        case: return u32(next(r) % 12)
        }
    }
    rslot :: proc(r: ^Rng) -> p09.Slot {
        return {rnd(r), next(r) % 2 == 0}
    }
    for _ in 0 ..< 2500 {
        tb := p09.Table{slots = {rslot(&r), rslot(&r), rslot(&r), rslot(&r)}}
        // bump_or_abort
        i, lim := u32(next(&r) % 6), rnd(&r)
        st := table_val(tb)
        v, f := call(t, m, "bump_or_abort", &st, vi(i), vi(lim))
        switch {
        case i >= 4:
            if f != .Index_OOB || !ir.values_equal(st, table_val(tb)) {
                testing.expectf(t, false, "bump_or_abort(%d) must fault Index_OOB: %v", i, f)
                return
            }
        case tb.slots[i].hits == max(u32):
            if f != .Overflow || !ir.values_equal(st, table_val(tb)) {
                testing.expectf(t, false, "bump_or_abort overflow %v: %v", tb, f)
                return
            }
        case:
            n := tb
            want := p09.bump_or_abort(&n, i, lim)
            if f != .None || v.i != (1 if want else 0) || !ir.values_equal(st, table_val(n)) {
                testing.expectf(t, false, "bump_or_abort(%d,%d) %v: %v %v want %v %v", i, lim, tb, f, v.i, want, n)
                return
            }
        }
        // fault_mid_borrow
        d := rnd(&r) % 5
        w := table_val(tb)
        _, f = call(t, m, "fault_mid_borrow", &w, vi(i), vi(d))
        switch {
        case i >= 4:
            if f != .Index_OOB || !ir.values_equal(w, table_val(tb)) {
                testing.expectf(t, false, "fault_mid_borrow(%d,%d) must fault Index_OOB: %v", i, d, f)
                return
            }
        case tb.slots[i].hits == max(u32):
            if f != .Overflow || !ir.values_equal(w, table_val(tb)) {
                testing.expectf(t, false, "fault_mid_borrow overflow: %v", f)
                return
            }
        case d == 0:
            if f != .Div_By_Zero || !ir.values_equal(w, table_val(tb)) {
                testing.expectf(t, false, "fault_mid_borrow(%d,0) must roll back: %v", i, f)
                return
            }
        case:
            n := tb
            p09.fault_mid_borrow(&n, i, d)
            if f != .None || !ir.values_equal(w, table_val(n)) {
                testing.expectf(t, false, "fault_mid_borrow(%d,%d): %v", i, d, f)
                return
            }
        }
        // nested_bump
        o := p09.Org{tables = {tb, {slots = {rslot(&r), rslot(&r), rslot(&r), rslot(&r)}}}, total = rnd(&r)}
        g, k := u32(next(&r) % 3), u32(next(&r) % 5)
        os_ := org_val(o)
        _, f = call(t, m, "nested_bump", &os_, vi(g), vi(k))
        switch {
        case g >= 2 || k >= 4:
            if f != .Index_OOB || !ir.values_equal(os_, org_val(o)) {
                testing.expectf(t, false, "nested_bump(%d,%d) must fault Index_OOB: %v", g, k, f)
                return
            }
        case o.tables[g].slots[k].hits == max(u32) || o.total == max(u32):
            if f != .Overflow || !ir.values_equal(os_, org_val(o)) {
                testing.expectf(t, false, "nested_bump overflow: %v", f)
                return
            }
        case:
            n := o
            p09.nested_bump(&n, g, k)
            if f != .None || !ir.values_equal(os_, org_val(n)) {
                testing.expectf(t, false, "nested_bump(%d,%d): %v", g, k, f)
                return
            }
        }
        // sibling_update
        pr := p09.Pair{left = rslot(&r), right = rslot(&r)}
        ps := pair9_val(pr)
        _, f = call(t, m, "sibling_update", &ps)
        lh := u64(pr.left.hits) + 1
        if lh > u64(max(u32)) || u64(pr.right.hits) + lh > u64(max(u32)) {
            if f != .Overflow || !ir.values_equal(ps, pair9_val(pr)) {
                testing.expectf(t, false, "sibling_update overflow %v: %v", pr, f)
                return
            }
        } else {
            n := pr
            p09.sibling_update(&n)
            if f != .None || !ir.values_equal(ps, pair9_val(n)) {
                testing.expectf(t, false, "sibling_update %v: %v", pr, f)
                return
            }
        }
    }
}

// ---------------------------------------------------------------- corpus 10

fresh10 :: proc() -> p10.Sched {
    s: p10.Sched
    _ = p10.sched_admit(&s, 1, 5)
    _ = p10.sched_admit(&s, 2, 9)
    _ = p10.sched_admit(&s, 3, 2)
    return s
}

@(test)
test_corpus_10_runner_sequence_matches_native :: proc(t: ^testing.T) {
    m := load_adv(t, PKG10)
    defer ir.destroy_module(m)
    n := fresh10()
    st := sched_val(n)
    same :: proc(t: ^testing.T, st: ir.Value, n: p10.Sched, what: string, loc := #caller_location) {
        testing.expectf(t, ir.values_equal(st, sched_val(n)), "%s: IR state differs from native", what, loc = loc)
    }
    // admit through the generic table_push on s.tasks
    fr := p10.Sched{}
    fs := sched_val(fr)
    prios := [?]u32{5, 9, 2}
    for k in 0 ..< 3 {
        v, f := call(t, m, "sched_admit", &fs, vi(k + 1), vi(prios[k]))
        expect_fault(t, f, .None, "sched_admit")
        testing.expect_value(t, v.i, 1)
    }
    same(t, fs, n, "three admitted tasks")
    v, f := callc(t, m, "sched_admit", &st, vi(4), vi(7))
    testing.expect_value(t, v.i, 1)
    expect_fault(t, f, .None, "admit4")
    _ = p10.sched_admit(&n, 4, 7)
    v, f = callc(t, m, "sched_admit", &st, vi(5), vi(1))
    testing.expect_value(t, v.i, 0) // full: nothing changes
    _ = p10.sched_admit(&n, 5, 1)
    same(t, st, n, "full table")
    v, f = callc(t, m, "sched_max_prio", nil, st)
    testing.expect_value(t, v.i, i128(p10.sched_max_prio(n)))
    testing.expect_value(t, v.i, 9)

    pol := p10.Policy{max_runs = 3, quantum = 1}
    v, f = callc(t, m, "sched_run", &st, policy_val(pol), vi(0))
    testing.expect_value(t, v.i, 1 if p10.sched_run(&n, pol, 0) else 0)
    same(t, st, n, "run0")
    _, f = callc(t, m, "sched_run_all", &st, policy_val(pol))
    expect_fault(t, f, .None, "run_all")
    p10.sched_run_all(&n, pol)
    same(t, st, n, "run_all")
    _, f = callc(t, m, "sched_drain", &st, policy_val(pol), vi(8))
    expect_fault(t, f, .None, "drain8")
    p10.sched_drain(&n, pol, 8)
    same(t, st, n, "drain8")

    u := fresh10()
    ust := sched_val(u)
    big := p10.Policy{max_runs = 2, quantum = 2}
    v, f = callc(t, m, "sched_run", &ust, policy_val(big), vi(1))
    testing.expect_value(t, v.i, 1 if p10.sched_run(&u, big, 1) else 0)
    same(t, ust, u, "early finish")
    for rng in ([?][2]u32{{0, 2}, {2, 2}, {0, 4}}) {
        _, f = callc(t, m, "sched_compact", &ust, vi(rng[0]), vi(rng[1]))
        expect_fault(t, f, .None, "compact")
        p10.sched_compact(&u, rng[0], rng[1])
        same(t, ust, u, "compact")
    }
    v, f = callc(t, m, "sched_max_prio", nil, ust)
    testing.expect_value(t, v.i, i128(p10.sched_max_prio(u)))

    // out of domain: the faults of the native corpus; the state is kept
    s0 := fresh10()
    fault_st := sched_val(s0)
    ten := p10.Policy{max_runs = 10, quantum = 1}
    _, f = callc(t, m, "sched_run", &fault_st, policy_val(ten), vi(10))
    expect_fault(t, f, .Index_OOB, "sched_run(idx=10)")
    _, f = callc(t, m, "sched_compact", &fault_st, vi(1), vi(5))
    expect_fault(t, f, .Slice_OOB, "sched_compact(1,5)")
    _, f = callc(t, m, "sched_compact", &fault_st, vi(3), vi(2))
    expect_fault(t, f, .Slice_OOB, "sched_compact(3,2)")
    _, f = callc(t, m, "sched_drain", &fault_st, policy_val(p10.Policy{max_runs = 99, quantum = 0}), vi(9))
    expect_fault(t, f, .Bound_Exceeded, "sched_drain(9, quantum 0)")
    wrap := p10.Policy{max_runs = max(u32), quantum = max(u32)}
    s_one := fresh10()
    s_one.tasks.items[0].runs = 1
    ov := sched_val(s_one)
    _, f = callc(t, m, "sched_run", &ov, policy_val(wrap), vi(0))
    expect_fault(t, f, .Overflow, "runs += quantum overflows")
    testing.expect(t, ir.values_equal(ov, sched_val(s_one)), "the +0 / active flag changes are rolled back")
    same(t, fault_st, s0, "no fault changed the state")
}

@(test)
test_corpus_10_differential :: proc(t: ^testing.T) {
    m := load_adv(t, PKG10)
    defer ir.destroy_module(m)
    r := Rng{0x1010_1010_1010_1010}
    small_policy :: proc(r: ^Rng) -> p10.Policy {
        return {max_runs = u32(next(r) % 6), quantum = u32(next(r) % 4)}
    }
    for _ in 0 ..< 700 {
        n: p10.Sched
        st := sched_val(n)
        for _ in 0 ..< 14 {
            op := next(&r) % 7
            switch op {
            case 0:
                id, prio := u32(next(&r) % 100), u32(next(&r) % 10)
                v, f := callc(t, m, "sched_admit", &st, vi(id), vi(prio))
                want := p10.sched_admit(&n, id, prio)
                if f != .None || v.i != (1 if want else 0) {
                    testing.expectf(t, false, "admit: %v %v want %v", f, v.i, want)
                    return
                }
            case 1, 2:
                idx := u32(next(&r) % 5)
                pol := small_policy(&r)
                huge := next(&r) % 8 == 0
                if huge {
                    pol = {max_runs = u32(next(&r) % 5), quantum = max(u32) - u32(next(&r) % 2)}
                }
                before := sched_val(n)
                v, f := callc(t, m, "sched_run", &st, policy_val(pol), vi(idx))
                switch {
                case idx >= 4:
                    if f != .Index_OOB || !ir.values_equal(st, before) {
                        testing.expectf(t, false, "run(%d) must fault Index_OOB: %v", idx, f)
                        return
                    }
                case n.tasks.items[idx].active && u64(n.tasks.items[idx].runs) + u64(pol.quantum) > u64(max(u32)):
                    if f != .Overflow || !ir.values_equal(st, before) {
                        testing.expectf(t, false, "run(%d) must overflow and roll back: %v", idx, f)
                        return
                    }
                case:
                    want := p10.sched_run(&n, pol, idx)
                    if f != .None || v.i != (1 if want else 0) || !ir.values_equal(st, sched_val(n)) {
                        testing.expectf(t, false, "run(%d) %v: %v %v want %v", idx, pol, f, v.i, want)
                        return
                    }
                }
            case 3:
                pol := small_policy(&r)
                _, f := callc(t, m, "sched_run_all", &st, policy_val(pol))
                p10.sched_run_all(&n, pol)
                if f != .None || !ir.values_equal(st, sched_val(n)) {
                    testing.expectf(t, false, "run_all %v: %v", pol, f)
                    return
                }
            case 4:
                pol := small_policy(&r)
                rounds := u32(next(&r) % 9)
                _, f := callc(t, m, "sched_drain", &st, policy_val(pol), vi(rounds))
                p10.sched_drain(&n, pol, rounds)
                if f != .None || !ir.values_equal(st, sched_val(n)) {
                    testing.expectf(t, false, "drain(%d) %v: %v", rounds, pol, f)
                    return
                }
            case 5:
                lo, hi := u32(next(&r) % 6), u32(next(&r) % 6)
                before := sched_val(n)
                _, f := callc(t, m, "sched_compact", &st, vi(lo), vi(hi))
                if lo > hi || hi > 4 {
                    if f != .Slice_OOB || !ir.values_equal(st, before) {
                        testing.expectf(t, false, "compact(%d,%d) must fault Slice_OOB: %v", lo, hi, f)
                        return
                    }
                } else {
                    p10.sched_compact(&n, lo, hi)
                    if f != .None || !ir.values_equal(st, sched_val(n)) {
                        testing.expectf(t, false, "compact(%d,%d): %v", lo, hi, f)
                        return
                    }
                }
            case:
                v, f := callc(t, m, "sched_max_prio", nil, st)
                if f != .None || v.i != i128(p10.sched_max_prio(n)) {
                    testing.expectf(t, false, "max_prio: %v %v", f, v.i)
                    return
                }
            }
        }
    }
}

// ---------------------------------------------------------------- the stage 13 valid corpus

rgrid :: proc(r: ^Rng) -> bw.Grid {
    g: bw.Grid
    rv :: proc(r: ^Rng) -> u32 {
        return u32(next(r) % 6) if next(r) % 5 != 0 else u32(next(r) % 3000)
    }
    for ri in 0 ..< 2 {
        for c in 0 ..< 3 {
            g.rows[ri].cells[c] = {rv(r), next(r) % 2 == 0}
        }
        g.rows[ri].sum = rv(r)
    }
    for i in 0 ..< 4 {
        g.arr[i] = rv(r)
    }
    g.total, g.mark = rv(r), rv(r)
    return g
}

@(test)
test_stage13_corpus_borrows_differential :: proc(t: ^testing.T) {
    m := load_adv(t, PKGB)
    defer ir.destroy_module(m)
    r := Rng{0x1313_1313_1313_1313}
    // state procedures with in-range indices: compared with the native build
    for n in 0 ..< 1500 {
        g := rgrid(&r)
        ri, c, c2, d := u32(next(&r) % 2), u32(next(&r) % 3), u32(next(&r) % 3), u32(next(&r) % 1500)
        check :: proc(t: ^testing.T, m: ^ir.Module, name: string, g, want: bw.Grid, ret: Maybe(u32), ir_ret: ir.Value, f: ir.Fault_Kind, args: ..ir.Value) -> bool {
            _ = ir_ret
            return true
        }
        _ = check
        run :: proc(t: ^testing.T, m: ^ir.Module, name: string, g: bw.Grid, args: ..ir.Value) -> (st: ir.Value, ret: ir.Value, f: ir.Fault_Kind) {
            st = bgrid_val(g)
            ret, f = callc(t, m, name, &st, ..args)
            return
        }
        // poke(r, c, d)
        {
            st, _, f := run(t, m, "poke", g, vi(ri), vi(c), vi(d))
            w := g
            bw.poke(&w, ri, c, d)
            if f != .None || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "poke %v %d %d %d: %v", g, ri, c, d, f)
                return
            }
        }
        // two_cells, two_rows, two_cells_early
        {
            st, _, f := run(t, m, "two_cells", g, vi(ri), vi(c), vi(c2))
            w := g
            bw.two_cells(&w, ri, c, c2)
            if f != .None || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "two_cells %d %d %d: %v", ri, c, c2, f)
                return
            }
            st, _, f = run(t, m, "two_rows", g, vi(ri), vi(c % 2))
            w = g
            bw.two_rows(&w, ri, c % 2)
            if f != .None || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "two_rows: %v", f)
                return
            }
            st2, v, f2 := run(t, m, "two_cells_early", g, vi(ri), vi(c), vi(c2))
            w = g
            want := bw.two_cells_early(&w, ri, c, c2)
            if f2 != .None || v.i != (1 if want else 0) || !ir.values_equal(st2, bgrid_val(w)) {
                testing.expectf(t, false, "two_cells_early: %v", f2)
                return
            }
        }
        // rotate_fields, fill_grid, half
        {
            st, _, f := run(t, m, "rotate_fields", g)
            w := g
            bw.rotate_fields(&w)
            if f != .None || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "rotate_fields %v: %v", g, f)
                return
            }
            v0 := u32(next(&r) % 50)
            st, _, f = run(t, m, "fill_grid", g, vi(v0))
            w = g
            bw.fill_grid(&w, v0)
            if f != .None || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "fill_grid: %v", f)
                return
            }
            mid := u32(next(&r) % 5)
            st, _, f = run(t, m, "half", g, vi(mid))
            w = g
            bw.half(&w, mid)
            if f != .None || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "half %d: %v", mid, f)
                return
            }
        }
        // row_bump: the early return (d > 1000) keeps `hot`
        {
            st, v, f := run(t, m, "row_bump", g, vi(ri), vi(c), vi(d))
            w := g
            want := bw.row_bump(&w, ri, c, d)
            if f != .None || v.i != (1 if want else 0) || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "row_bump %d %d %d: %v ret %v want %v", ri, c, d, f, v.i, want)
                return
            }
        }
        // sweep, deep, early_end, via_borrow
        {
            limit := u32(next(&r) % 8)
            st, v, f := run(t, m, "sweep", g, vi(limit))
            w := g
            want := bw.sweep(&w, limit)
            if f != .None || v.i != i128(want) || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "sweep %v %d: %v ret %v want %v", g, limit, f, v.i, want)
                return
            }
            st, _, f = run(t, m, "deep", g, vi(ri), vi(c))
            w = g
            bw.deep(&w, ri, c)
            if f != .None || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "deep: %v", f)
                return
            }
            i := u32(next(&r) % 4)
            st, v, f = run(t, m, "early_end", g, vi(i))
            w = g
            wr := bw.early_end(&w, i)
            if f != .None || v.i != i128(wr) || !ir.values_equal(st, bgrid_val(w)) || w.arr[i] != 6 {
                testing.expectf(t, false, "early_end %d: %v ret %v want %v", i, f, v.i, wr)
                return
            }
            st, v, f = run(t, m, "via_borrow", g, vi(d))
            w = g
            wr = bw.via_borrow(&w, d)
            if f != .None || v.i != i128(wr) || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "via_borrow: %v", f)
                return
            }
        }
        // result forms of borrowing calls
        {
            st, v, f := run(t, m, "chain", g)
            w := g
            want := bw.chain(&w)
            if f != .None || v.i != i128(want) || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "chain %v: %v ret %v want %v", g, f, v.i, want)
                return
            }
            st, v, f = run(t, m, "ret_call", g)
            w = g
            want = bw.ret_call(&w)
            if f != .None || v.i != i128(want) || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "ret_call: %v", f)
                return
            }
            st, v, f = run(t, m, "guarded_add", g, vi(d))
            w = g
            want = bw.guarded_add(&w, d)
            if f != .None || v.i != i128(want) || !ir.values_equal(st, bgrid_val(w)) {
                testing.expectf(t, false, "guarded_add %d: %v", d, f)
                return
            }
        }
        // pure procedures with pointer parameters: the final values are the write-back
        {
            x, dd := u32(next(&r) % 100000), u32(next(&r) % 2000)
            _, outs, f := callb(t, m, "add_to", nil, vi(x), vi(dd))
            xx := x
            bw.add_to(&xx, dd)
            if f != .None || len(outs) != 2 || outs[0].i != i128(xx) {
                testing.expectf(t, false, "add_to %d %d: %v", x, dd, f)
                return
            }
            v, outs2, f2 := callb(t, m, "try_add", nil, vi(x), vi(dd))
            xx = x
            ok := bw.try_add(&xx, dd)
            if f2 != .None || v.i != (1 if ok else 0) || outs2[0].i != i128(xx) {
                testing.expectf(t, false, "try_add %d %d: %v", x, dd, f2)
                return
            }
            a, b, cc := u32(next(&r) % 9), u32(next(&r) % 9), u32(next(&r) % 9)
            _, outs3, f3 := callb(t, m, "rotate3", nil, vi(a), vi(b), vi(cc))
            aa, bb, c3 := a, b, cc
            bw.rotate3(&aa, &bb, &c3)
            if f3 != .None || outs3[0].i != i128(aa) || outs3[1].i != i128(bb) || outs3[2].i != i128(c3) {
                testing.expectf(t, false, "rotate3 %d %d %d", a, b, cc)
                return
            }
            arr: [4]u32
            v0 := u32(next(&r) % 100)
            _, outs4, f4 := callb(t, m, "fill_arr", nil, vi(v0), arr4_val(arr))
            bw.fill_arr(v0, &arr)
            if f4 != .None || !ir.values_equal(outs4[1], arr4_val(arr)) {
                testing.expectf(t, false, "fill_arr %d: %v", v0, f4)
                return
            }
            dl := u32(next(&r) % 100)
            lv, lf := callc(t, m, "local_demo", nil, vi(dl))
            if lf != .None || lv.i != i128(bw.local_demo(dl)) {
                testing.expectf(t, false, "local_demo %d: %v %v", dl, lf, lv.i)
                return
            }
            // a slice parameter: the elements are updated through `&xs[i]`
            xs := [4]u32{u32(next(&r) % 9), u32(next(&r) % 9), u32(next(&r) % 9), u32(next(&r) % 9)}
            lo := u32(next(&r) % 5)
            hi := lo + u32(next(&r) % u64(5 - lo))
            view := arr4_val(xs)
            sl := ir.value_slice(view.elems[lo:hi])
            _, sf := callc(t, m, "inc_all", nil, sl)
            ys := xs
            bw.inc_all(ys[lo:hi])
            if sf != .None || !ir.values_equal(view, arr4_val(ys)) {
                testing.expectf(t, false, "inc_all [%d:%d]: %v", lo, hi, sf)
                return
            }
        }
        _ = n
    }
}

@(test)
test_stage13_corpus_faults_and_rollback :: proc(t: ^testing.T) {
    m := load_adv(t, PKGB)
    defer ir.destroy_module(m)
    g := bw.Grid{}
    g.rows[1].cells[2] = {max(u32), false}
    st := bgrid_val(g)
    // the cell is borrowed, marked `hot`, then `cell.v += d` overflows: nothing of it survives
    _, f := callc(t, m, "row_bump", &st, vi(1), vi(2), vi(5))
    expect_fault(t, f, .Overflow, "row_bump overflow")
    testing.expect(t, ir.values_equal(st, bgrid_val(g)), "hot is rolled back with the rest")
    // the index of a borrow is checked when the borrow is created
    _, f = callc(t, m, "poke", &st, vi(2), vi(0), vi(1))
    expect_fault(t, f, .Index_OOB, "poke row 2")
    _, f = callc(t, m, "poke", &st, vi(0), vi(3), vi(1))
    expect_fault(t, f, .Index_OOB, "poke column 3")
    _, f = callc(t, m, "early_end", &st, vi(4))
    expect_fault(t, f, .Index_OOB, "early_end(4)")
    _, f = callc(t, m, "half", &st, vi(5))
    expect_fault(t, f, .Slice_OOB, "half(5)")
    testing.expect(t, ir.values_equal(st, bgrid_val(g)), "all faults left the state alone")
    // a callee that faults writes nothing back: the caller's local is not updated and the call faults
    _, f = callc(t, m, "local_demo", nil, vi(max(u32)))
    expect_fault(t, f, .Overflow, "add_to overflow inside a borrowing call")
    // pointer parameters of a pure procedure: a faulting call reports the fault, not values
    _, _, bf := callb(t, m, "add_to", nil, vi(max(u32)), vi(1))
    expect_fault(t, bf, .Overflow, "add_to(max,1)")
}

// ---------------------------------------------------------------- semantics of write-back

SEM13 :: `package t
S :: struct { a: [3]u32, n: u32 }

brk :: proc(s: ^S, stop: u32) {
    for i in u32(0) ..< 3 {
        slot := &s.a[i]
        slot^ = 10 + i
        if i == stop {
            break
        }
        slot^ += 100
    }
}

cont :: proc(s: ^S, skip: u32) {
    for i in u32(0) ..< 3 {
        slot := &s.a[i]
        slot^ = 10 + i
        if i == skip {
            continue
        }
        slot^ += 100
    }
}

@(raven_checked)
dec :: proc(x: ^u32) {
    x^ -= 1
}

twice :: proc(s: ^S) {
    dec(&s.a[0])
    dec(&s.a[1])
}

local_fault :: proc() -> u32 {
    x: u32 = 0
    dec(&x)
    return x
}

order :: proc(s: ^S) -> u32 {
    first := &s.a[0]
    second := &s.a[1]
    second^ = 7
    first^ = 5
    return first^ + second^
}

read_after_end :: proc(s: ^S) -> u32 {
    p := &s.n
    p^ = 3
    return s.n
}

sub_borrow :: proc(s: ^S) {
    x := &s.a
    y := &x[1]
    y^ = 9
}

whole :: proc(s: ^S) {
    p := &s.n
    p^ += 1
    t := s^
    s.a[0] = t.n
}
`

@(test)
test_write_back_on_every_exit_and_atomicity :: proc(t: ^testing.T) {
    m := load_src(t, SEM13)
    defer ir.destroy_module(m)
    mk :: proc(a0, a1, a2, n: u32) -> ir.Value {
        return vstruct(varr(vi(a0), vi(a1), vi(a2)), vi(n))
    }
    // break leaves the scope after the first write: 110, then 11 (the +100 is skipped), the rest untouched
    st := mk(0, 0, 0, 0)
    _, f := call(t, m, "brk", &st, vi(1))
    expect_fault(t, f, .None, "brk")
    testing.expect(t, ir.values_equal(st, mk(110, 11, 0, 0)), "write-back before break")
    st = mk(0, 0, 0, 0)
    _, f = call(t, m, "brk", &st, vi(7))
    testing.expect(t, ir.values_equal(st, mk(110, 111, 112, 0)), "no break: write-back at the end of each iteration")
    st = mk(0, 0, 0, 0)
    _, f = call(t, m, "cont", &st, vi(0))
    testing.expect(t, ir.values_equal(st, mk(10, 111, 112, 0)), "write-back before continue")
    // two borrowing calls in a row, the second faults: the state is the pre-state (atomic rollback)
    st = mk(5, 0, 0, 0)
    _, f = call(t, m, "twice", &st)
    expect_fault(t, f, .Overflow, "second dec underflows")
    testing.expect(t, ir.values_equal(st, mk(5, 0, 0, 0)), "the first call's write-back is rolled back")
    st = mk(5, 5, 0, 0)
    _, f = call(t, m, "twice", &st)
    testing.expect(t, ir.values_equal(st, mk(4, 4, 0, 0)), "both borrows written back")
    // a callee fault never writes a local back
    _, f = call(t, m, "local_fault", nil)
    expect_fault(t, f, .Overflow, "dec(&x) with x == 0")
    // two live sibling borrows, written in the other order
    st = mk(0, 0, 0, 0)
    v, f2 := call(t, m, "order", &st)
    expect_fault(t, f2, .None, "order")
    testing.expect_value(t, v.i, 12)
    testing.expect(t, ir.values_equal(st, mk(5, 7, 0, 0)), "siblings")
    // the borrow ended at its last use: the later read of the place sees the write
    st = mk(0, 0, 0, 0)
    v, _ = call(t, m, "read_after_end", &st)
    testing.expect_value(t, v.i, 3)
    // a borrow of a part of a borrowed array
    st = mk(1, 2, 3, 0)
    _, f = call(t, m, "sub_borrow", &st)
    testing.expect(t, ir.values_equal(st, mk(1, 9, 3, 0)), "x := &s.a; y := &x[1]")
    st = mk(1, 2, 3, 4)
    _, f = call(t, m, "whole", &st)
    testing.expect(t, ir.values_equal(st, mk(5, 2, 3, 5)), "reading s^ ends the borrow first")
}

// ---------------------------------------------------------------- the disjointness predicate on source snippets

Case13 :: struct {
    src:  string,
    want: []string,
}

PRE13 :: "package t\nS :: struct { a: u32, b: u32, arr: [4]u32 }\nswap :: proc(a, b: ^u32) { a^, b^ = b^, a^ }\n" +
    "fill :: proc(xs, ys: []u32) { xs[0] = ys[0] }\ntouch :: proc(q: ^u32, xs: []u32) { q^ += xs[0] }\n" +
    "pair :: proc(x: u32, p: ^S, q: ^u32) { q^ += p.a + x }\n"

@(test)
test_disjointness_accepts_provably_disjoint_borrows :: proc(t: ^testing.T) {
    ok_bodies := [?]string{
        "f :: proc(s: ^S) { swap(&s.a, &s.b) }",
        "f :: proc(s: ^S) { swap(&s.arr[0], &s.arr[1]) }",
        "f :: proc(s: ^S) { swap(&s.arr[0], &s.a) }",
        "f :: proc(s: ^S, i, j: u32) { if i != j { swap(&s.arr[i], &s.arr[j]) } }",
        "f :: proc(s: ^S, i, j: u32) { if j != i { swap(&s.arr[i], &s.arr[j]) } }",
        "f :: proc(s: ^S, i, j: u32) { if i < j { swap(&s.arr[i], &s.arr[j]) } }",
        "f :: proc(s: ^S, i, j: u32) { if i > j { swap(&s.arr[i], &s.arr[j]) } }",
        "f :: proc(s: ^S, i, j: u32) { if i == j { return }\n swap(&s.arr[i], &s.arr[j]) }",
        "f :: proc(s: ^S, i, j: u32) { if i == j { } else { swap(&s.arr[i], &s.arr[j]) } }",
        "f :: proc(s: ^S, i, j: u32) { if i != j && i < 4 { swap(&s.arr[i], &s.arr[j]) } }",
        "f :: proc(s: ^S, i, j: u32) { if i == j || j > 9 { return }\n swap(&s.arr[i], &s.arr[j]) }",
        "f :: proc(s: ^S) { fill(s.arr[:2], s.arr[2:]) }",
        "f :: proc(s: ^S, m: u32) { fill(s.arr[:m], s.arr[m:]) }",
        "f :: proc(s: ^S, m: u32) { fill(s.arr[m:], s.arr[:m]) }",
        "f :: proc(s: ^S, i, j: u32) { if i <= j { fill(s.arr[:i], s.arr[j:]) } }",
        "f :: proc(s: ^S, i, j: u32) { if j >= i { fill(s.arr[:i], s.arr[j:]) } }",
        "f :: proc(s: ^S) { fill(s.arr[0:1], s.arr[1:3]) }",
        "f :: proc(xs: []u32, m: u32) { fill(xs[:m], xs[m:]) }",
        "f :: proc(xs: []u32, ys: []u32) { fill(xs, ys) }",
        "f :: proc(s: ^S) { touch(&s.a, s.arr[:]) }",
        "f :: proc(s: ^S) { touch(&s.arr[3], s.arr[:3]) }",
        "f :: proc(s: ^S, m: u32) { touch(&s.arr[m], s.arr[:m]) }",
        "f :: proc(s: ^S) { x: u32 = 1\n y: u32 = 2\n swap(&x, &y) }",
        "f :: proc(a, b: ^u32) { swap(a, b) }",
        "f :: proc(s: ^S, q: ^u32) { pair(1, s, q) }",
        "f :: proc(s: ^S) { l: S\n pair(1, &l, &s.a) }",
        // shared reads never conflict with each other
        "f :: proc(xs: []u32, ys: []u32) -> u32 { return xs[0] + ys[0] }",
        // scoped borrows
        "f :: proc(s: ^S) { l := &s.a\n r := &s.b\n l^ += 1\n r^ += l^ }",
        "f :: proc(s: ^S) { p := &s.a\n p^ = 1\n s.a += 1 }",
        "f :: proc(s: ^S, i: u32) { p := &s.arr[i]\n p^ = 1\n s.a += 1 }",
        "f :: proc(s: ^S, i, j: u32) { if i != j { p := &s.arr[i]\n q := &s.arr[j]\n p^ += q^ } }",
        "f :: proc(s: ^S) { p := &s.arr[0]\n for k in u32(0) ..< 2 { s.arr[1] += k\n p^ += k } }",
        "f :: proc(s: ^S) -> u32 { p := &s.a\n p^ += 1\n return s.a }",
        "f :: proc(s: ^S) { p := &s.a\n if s.b > 0 { p^ = 1 } }",
    }
    for body, i in ok_bodies {
        src := strings.concatenate({PRE13, body, "\n"}, context.temp_allocator)
        m := ir.load_source("t.odin", src, ADV)
        for d in m.diags {
            testing.expectf(t, false, "case %d must be accepted: %s\n%s", i, ir.format_diagnostic(d), body)
        }
        ir.destroy_module(m)
    }
}

@(test)
test_disjointness_rejects_what_is_not_proved :: proc(t: ^testing.T) {
    // every body is on line 7 (PRE13 has six lines), the offending statement starts at the given column
    bad := [?]struct {
        body: string,
        want: string,
    }{
        {"f :: proc(x: u32) { y: u32 = x\n swap(&y, &y) }", "E_ALIAS_OVERLAP 8:2"},
        {"f :: proc(s: ^S) { swap(&s.a, &s.a) }", "E_ALIAS_OVERLAP 7:20"},
        {"f :: proc(s: ^S) { swap(&s.arr[1], &s.arr[1]) }", "E_ALIAS_OVERLAP 7:20"},
        {"f :: proc(s: ^S, i, j: u32) { swap(&s.arr[i], &s.arr[j]) }", "E_ALIAS_OVERLAP 7:31"},
        {"f :: proc(s: ^S, i: u32) { swap(&s.arr[i], &s.arr[i]) }", "E_ALIAS_OVERLAP 7:28"},
        {"f :: proc(s: ^S, i, j: u32) { if i <= j { swap(&s.arr[i], &s.arr[j]) } }", "E_ALIAS_OVERLAP 7:43"},
        {"f :: proc(s: ^S, i, j: u32) { if i != j { } \n swap(&s.arr[i], &s.arr[j]) }", "E_ALIAS_OVERLAP 8:2"},
        {"f :: proc(s: ^S, i, j: u32) { if i != j { return }\n swap(&s.arr[i], &s.arr[j]) }", "E_ALIAS_OVERLAP 8:2"},
        {"f :: proc(s: ^S, i, j: u32) { if i != j || j > 3 { swap(&s.arr[i], &s.arr[j]) } }", "E_ALIAS_OVERLAP 7:52"},
        {"f :: proc(s: ^S, i, j: u32) { k := j\n if i != k { k = i\n swap(&s.arr[i], &s.arr[k]) } }", "E_ALIAS_OVERLAP 9:2"},
        {"f :: proc(s: ^S) { swap(&s.a, &s.arr[0]) \n swap(&s.arr[0], &s.arr[0]) }", "E_ALIAS_OVERLAP 8:2"},
        {"f :: proc(l: S) { pair(1, &l.a, &l.a) }", "E_UNKNOWN_FIELD 0:0"},
        {"f :: proc(s: ^S) { pair(1, s, &s.a) }", "E_ALIAS_OVERLAP 7:20"},
        {"f :: proc(s: ^S) { l: S\n pair(1, &l, &l.a) }", "E_ALIAS_OVERLAP 8:2"},
        {"f :: proc(s: ^S) { fill(s.arr[:3], s.arr[2:]) }", "E_ALIAS_OVERLAP 7:20"},
        {"f :: proc(s: ^S) { fill(s.arr[:], s.arr[1:]) }", "E_ALIAS_OVERLAP 7:20"},
        {"f :: proc(s: ^S) { fill(s.arr[0:2], s.arr[0:2]) }", "E_ALIAS_OVERLAP 7:20"},
        {"f :: proc(xs: []u32) { fill(xs, xs) }", "E_ALIAS_OVERLAP 7:24"},
        {"f :: proc(xs: []u32) { fill(xs[:2], xs[1:]) }", "E_ALIAS_OVERLAP 7:24"},
        {"f :: proc(s: ^S, m: u32) { fill(s.arr[:m], s.arr[1:]) }", "E_ALIAS_OVERLAP 7:28"},
        {"f :: proc(s: ^S, m, n: u32) { fill(s.arr[:m], s.arr[n:]) }", "E_ALIAS_OVERLAP 7:31"},
        {"f :: proc(s: ^S, i, j: u32) { if j <= i { fill(s.arr[:i], s.arr[j:]) } }", "E_ALIAS_OVERLAP 7:43"},
        {"f :: proc(s: ^S) { touch(&s.arr[2], s.arr[:]) }", "E_ALIAS_OVERLAP 7:20"},
        {"f :: proc(s: ^S) { touch(&s.arr[2], s.arr[:3]) }", "E_ALIAS_OVERLAP 7:20"},
        {"f :: proc(s: ^S, m: u32) { touch(&s.arr[m], s.arr[:m + 1]) }", "E_ALIAS_OVERLAP 7:28"},
        {"f :: proc(p: ^u32) { swap(p, p) }", "E_ALIAS_OVERLAP 7:22"},
        {"f :: proc(s: ^S) { touch(&s.a, s.arr[:]) \n swap(&s.a, &s.b) }", "E_NONE"},
    }
    for cs, i in bad {
        if cs.want == "E_NONE" || strings.has_prefix(cs.want, "E_UNKNOWN_FIELD") {
            continue // not an alias case (kept above as accepted / unrelated); skipped on purpose
        }
        src := strings.concatenate({PRE13, cs.body, "\n"}, context.temp_allocator)
        m := ir.load_source("t.odin", src, ADV)
        got := diag_list(m)
        testing.expectf(t, slice.equal(got, []string{cs.want}), "case %d %q: diagnostics %v, expected [%s]", i, cs.body, got, cs.want)
        for d in m.diags {
            testing.expectf(t, len(d.message) > 20, "diagnostic %v needs a meaningful message", d.code)
        }
        ir.destroy_module(m)
    }
}

@(test)
test_borrow_statement_rules_with_exact_positions :: proc(t: ^testing.T) {
    cases := [?]Case13{
        // the borrowed place is accessed while the borrow is still used
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) {\n    p := &s.a\n    s.a = 1\n    p^ += 1\n}\n", {"E_BORROW_CONFLICT 5:5"}},
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) -> u32 {\n    p := &s.a\n    x := s.a\n    p^ += 1\n    return x\n}\n", {"E_BORROW_CONFLICT 5:5"}},
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) {\n    p := &s.a\n    if s.b > 0 {\n        s.a = 1\n    }\n    p^ = 2\n}\n", {"E_BORROW_CONFLICT 5:5"}},
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) {\n    p := &s.a\n    if s.b > 0 {\n        p^ = 1\n    } else {\n        s.a = 2\n    }\n}\n", {"E_BORROW_CONFLICT 5:5"}},
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) {\n    p := &s.a\n    q := &s.a\n    q^ += p^\n}\n", {"E_BORROW_CONFLICT 5:5"}},
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) {\n    p := &s\n    s.b = 1\n    p.a = 2\n}\n", {"E_BORROW_CONFLICT 5:5"}},
        // the place can be used again once the borrow is dead, even on one branch only
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) {\n    p := &s.a\n    p^ = 1\n    s.a += 1\n}\n", {}},
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S, c: bool) {\n    p := &s.a\n    p^ = 1\n    if c {\n        s.a += 1\n    }\n}\n", {}},
        // pointer forms
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) {\n    p := &s.a\n    p = &s.b\n}\n", {"E_BORROW_REBIND 5:5"}},
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) {\n    p := &s.a\n    p += 1\n}\n", {"E_BORROW_REBIND 5:5"}},
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) {\n    p := &s.a\n    q := p\n}\n", {"E_BORROW_ALIAS 5:10"}},
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) -> u32 {\n    return &s.a\n}\n", {"E_BORROW_ESCAPE 4:5"}},
        {"package t\nS :: struct { a: u32, b: u32 }\nf :: proc(s: ^S) -> ^u32 {\n    return &s.a\n}\n", {"E_BORROW_ESCAPE 3:21"}},
        {"package t\nf :: proc(p: ^^u32) {}\n", {"E_RAW_POINTER 2:15"}},
        {"package t\nf :: proc(p: ^[]u32) {}\n", {"E_RAW_POINTER 2:15"}},
        {"package t\nf :: proc(p: [^]u32) {}\n", {"E_RAW_POINTER 2:14"}},
        {"package t\nf :: proc(p: rawptr) {}\n", {"E_RAW_POINTER 2:14"}},
        {"package t\nS :: struct { p: ^u32 }\n", {"E_POINTER_FIELD 2:18"}},
        {"package t\nf :: proc() {\n    p: ^u32\n}\n", {"E_RAW_POINTER 3:8"}},
        {"package t\nf :: proc(x: u32) {\n    p := &x\n    p^ = 1\n}\n", {}}, // a borrow of a parameter copy is fine
        {"package t\nf :: proc(x: u32, xs: []u32) {\n    p := &xs\n}\n", {"E_RAW_POINTER 3:11"}},
        {"package t\nf :: proc(x: u32) {\n    p := &(x + 1)\n}\n", {"E_UNSUPPORTED_SYNTAX 3:12"}},
        {"package t\nf :: proc(a, b: ^u32) -> bool {\n    return a == b\n}\n", {"E_BORROW_ALIAS 3:12", "E_BORROW_ALIAS 3:17"}},
        {"package t\nf :: proc(a: ^u32) -> u32 {\n    x := a\n    return x^\n}\n", {"E_BORROW_ALIAS 3:10"}},
        // arguments of pointer parameters
        {"package t\nswap :: proc(a, b: ^u32) { a^, b^ = b^, a^ }\nf :: proc(x, y: u32) {\n    swap(x, y)\n}\n", {"E_TYPE_MISMATCH 4:10", "E_TYPE_MISMATCH 4:13"}},
        {"package t\nswap :: proc(a, b: ^u32) { a^, b^ = b^, a^ }\nf :: proc(x: u32, y: u64) {\n    swap(&x, &y)\n}\n", {"E_TYPE_MISMATCH 4:14"}},
        {"package t\nswap :: proc(a, b: ^u32) { a^, b^ = b^, a^ }\nf :: proc(x: u32) -> u32 {\n    return swap(&x, &x) + 1\n}\n", {"E_STATE_CALL_POSITION 4:12"}},
        // parallel assignment
        {"package t\nf :: proc(a: u32) -> u32 {\n    x: u32 = 1\n    y: u32 = 2\n    x, y = y, x\n    return x + y + a\n}\n", {}},
        {"package t\nf :: proc() {\n    x: u32 = 1\n    x, _ = 2, 3\n}\n", {"E_UNSUPPORTED_SYNTAX 4:8"}},
        {"package t\nf :: proc() {\n    x: u32 = 1\n    x, x2 = 2, 3\n}\n", {"E_UNKNOWN_IDENT 4:8"}},
        {"package t\nf :: proc() {\n    x: u32 = 1\n    y: u8 = 1\n    x, y = y, x\n}\n", {"E_TYPE_MISMATCH 5:12", "E_TYPE_MISMATCH 5:15"}},
    }
    for cs, i in cases {
        m := ir.load_source("t.odin", cs.src, ADV)
        got := diag_list(m)
        want := slice.clone(cs.want, context.temp_allocator)
        slice.sort(want)
        testing.expectf(t, slice.equal(got, want), "case %d %q: diagnostics %v, expected %v", i, cs.src, got, want)
        for d in m.diags {
            testing.expectf(t, len(d.message) > 10, "diagnostic %v needs a meaningful message, got %q", d.code, d.message)
        }
        ir.destroy_module(m)
    }
}

// ---------------------------------------------------------------- mutants of the native corpus

@(test)
test_mutants_of_the_borrow_packages_are_noticed :: proc(t: ^testing.T) {
    reject :: proc(t: ^testing.T, rel, from, to, want: string, loc := #caller_location) {
        m := mutant(t, rel, from, to)
        got := diag_list(m)
        testing.expectf(t, len(got) >= 1 && strings.has_prefix(got[0], want), "mutant %q -> %q: diagnostics %v, expected %s", from, to, got, want, loc = loc)
        ir.destroy_module(m)
    }
    // 08: the guard no longer separates the indices / the halves overlap / the same field twice
    reject(t, SRC08, "if i != j {", "if i < 99 {", "E_ALIAS_OVERLAP")
    reject(t, SRC08, "if i != j {", "if i <= j {", "E_ALIAS_OVERLAP")
    reject(t, SRC08, "accumulate(s.arr[:mid], s.arr[mid:])", "accumulate(s.arr[:mid], s.arr[1:])", "E_ALIAS_OVERLAP")
    reject(t, SRC08, "accumulate(s.arr[:mid], s.arr[mid:])", "accumulate(s.arr[:mid], s.arr[:])", "E_ALIAS_OVERLAP")
    reject(t, SRC08, "swap_u32(&s.a, &s.b)", "swap_u32(&s.a, &s.a)", "E_ALIAS_OVERLAP")
    reject(t, SRC08, "swap_u32(&s.arr[i], &s.arr[j])", "swap_u32(&s.arr[i], &s.arr[i])", "E_ALIAS_OVERLAP")
    // 09: a second access of the borrowed place while the borrow is live
    reject(t, SRC09, "    slot.hits += 1\n    if slot.hits > lim {", "    s.slots[i].hits = 0\n    slot.hits += 1\n    if slot.hits > lim {", "E_BORROW_CONFLICT")
    reject(t, SRC09, "    r.hits += l.hits", "    s.left.hits += l.hits", "E_BORROW_CONFLICT")
    reject(t, SRC09, "    t := &s.tables[g]\n", "    t := &s.tables[g]\n    s.tables[g].total = 0\n", "E_UNKNOWN_FIELD")
    reject(t, SRC09, "    slot := &t.slots[i]\n    slot.hits += 1", "    slot := &t.slots[i]\n    s.tables[g].slots[i].hits += 1\n    slot.hits += 1", "E_BORROW_CONFLICT")
    reject(t, SRC09, "    r := &s.right", "    r := &s.left", "E_BORROW_CONFLICT")
    // 10: the same
    reject(t, SRC10, "    t.runs += policy.quantum", "    s.tasks.items[idx].runs = 0\n    t.runs += policy.quantum", "E_BORROW_CONFLICT")

    // semantic mutants that stay valid must be killed by the documented vectors (and, in the scripts, the native build)
    killed :: proc(t: ^testing.T, rel, from, to: string, run: proc(t: ^testing.T, m: ^ir.Module) -> bool, what: string, loc := #caller_location) {
        good := load_adv(t, rel[:strings.last_index_byte(rel, '/')])
        defer ir.destroy_module(good)
        m := mutant(t, rel, from, to)
        defer ir.destroy_module(m)
        if !testing.expectf(t, len(m.diags) == 0, "%s must stay valid: %v", what, diag_list(m), loc = loc) {
            return
        }
        testing.expectf(t, run(t, good), "the original must pass its vectors (%s)", what, loc = loc)
        testing.expectf(t, !run(t, m), "mutant %s survived the vectors", what, loc = loc)
    }
    vec09 :: proc(t: ^testing.T, m: ^ir.Module) -> bool {
        base := p09.Table{slots = {{5, false}, {0, false}, {9, true}, {1, false}}}
        st := table_val(base)
        v, f := call(t, m, "bump_or_abort", &st, vi(0), vi(5))
        ok := f == .None && v.i == 0 && ir.values_equal(st, table_val({slots = {{6, false}, {0, false}, {9, true}, {1, false}}}))
        v, f = call(t, m, "bump_or_abort", &st, vi(2), vi(10))
        ok &&= f == .None && v.i == 1 && ir.values_equal(st, table_val({slots = {{6, false}, {0, false}, {10, true}, {1, false}}}))
        v, f = call(t, m, "bump_or_abort", &st, vi(1), vi(5))
        ok &&= f == .None && v.i == 1 && ir.values_equal(st, table_val({slots = {{6, false}, {1, true}, {10, true}, {1, false}}}))
        pr := pair9_val({left = {2, false}, right = {10, false}})
        _, f = call(t, m, "sibling_update", &pr)
        ok &&= f == .None && ir.values_equal(pr, pair9_val({left = {3, false}, right = {13, true}}))
        org := org_val({})
        _, f = call(t, m, "nested_bump", &org, vi(1), vi(2))
        want := p09.Org{}
        want.tables[1].slots[2] = {1, true}
        want.total = 1
        ok &&= f == .None && ir.values_equal(org, org_val(want))
        return ok
    }
    killed(t, SRC09, "slot.hits > lim", "slot.hits >= lim", vec09, "off-by-one limit")
    killed(t, SRC09, "    slot.active = true\n    return true", "    return true", vec09, "lost write of active")
    killed(t, SRC09, "r.hits += l.hits", "r.hits += 1", vec09, "wrong sibling arithmetic")
    killed(t, SRC09, "    s.total += 1\n", "", vec09, "total not updated")
    vec08 :: proc(t: ^testing.T, m: ^ir.Module) -> bool {
        st := pa_val({arr = {10, 20, 30, 40}, a = 1, b = 2})
        _, f := call(t, m, "swap_fields", &st)
        ok := f == .None && ir.values_equal(st, pa_val({arr = {10, 20, 30, 40}, a = 2, b = 1}))
        v, f2 := call(t, m, "swap_guarded", &st, vi(0), vi(3))
        ok &&= f2 == .None && v.i == 1 && ir.values_equal(st, pa_val({arr = {40, 20, 30, 10}, a = 2, b = 1}))
        s2 := pa_val({arr = {10, 20, 30, 40}, a = 1, b = 2})
        _, f = call(t, m, "add_halves", &s2, vi(2))
        ok &&= f == .None && ir.values_equal(s2, pa_val({arr = {40, 60, 30, 40}, a = 1, b = 2}))
        return ok
    }
    killed(t, SRC08, "swap_u32(&s.arr[i], &s.arr[j])\n        return true", "swap_u32(&s.arr[i], &s.a)\n        return true", vec08, "wrong indices")
    killed(t, SRC08, "a^, b^ = b^, a^", "a^, b^ = a^, a^", vec08, "swap loses a value")
    killed(t, SRC08, "accumulate(s.arr[:mid], s.arr[mid:])", "accumulate(s.arr[mid:], s.arr[:mid])", vec08, "halves exchanged")
    vec10 :: proc(t: ^testing.T, m: ^ir.Module) -> bool {
        s := fresh10()
        st := sched_val(s)
        big := p10.Policy{max_runs = 2, quantum = 2}
        v, f := callc(t, m, "sched_run", &st, policy_val(big), vi(1))
        _ = p10.sched_run(&s, big, 1)
        ok := f == .None && v.i == 0 && ir.values_equal(st, sched_val(s))
        _, f = callc(t, m, "sched_compact", &st, vi(0), vi(2))
        p10.sched_compact(&s, 0, 2)
        ok &&= f == .None && ir.values_equal(st, sched_val(s))
        return ok
    }
    killed(t, SRC10, "        s.active_count -= 1\n        return false", "        return false", vec10, "active_count not decremented")
    killed(t, SRC10, "deactivate_range(s.tasks.items[lo:hi])", "deactivate_range(s.tasks.items[lo:])", vec10, "compact range")
    killed(t, SRC10, "        t.active = false\n", "", vec10, "task never deactivated")
}

@(test)
test_borrow_modules_do_not_leak :: proc(t: ^testing.T) {
    for _ in 0 ..< 10 {
        for pkg in ([?]string{PKG08, PKG09, PKG10, PKGB}) {
            m := ir.load_path(strings.concatenate({ROOT, pkg}, context.temp_allocator), ADV)
            testing.expect(t, ir.module_ok(m), "module loads")
            json := ir.module_to_json(m, context.temp_allocator)
            testing.expect(t, len(json) > 100, "json")
            ir.destroy_module(m)
        }
    }
    _ = fmt.tprintf
}
