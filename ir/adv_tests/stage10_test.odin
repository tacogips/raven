package adv_tests

// Stage 10 tests: fixed arrays, slices, nested updates, checked indexing and the
// loops those packages need, run through the real frontend (core:odin/parser) on
// the native corpus packages. The IR evaluator is compared with the natively
// compiled packages on in-domain vectors, and faults/boundaries are asserted
// against the exact Fault_Kind.
//
// Run with (see tests/adv_stage10.py):
//   odin test ir/adv_tests -collection:raven=tests/parity_native -collection:advc=tests/adv_corpus \
//        -custom-attribute:raven_checked,raven_wrap

import ir ".."
import ar "advc:stage10/valid/arrays"
import fa "raven:packages/01_fixed_arrays"
import sl "raven:packages/02_slices"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

ROOT :: #directory + "../../"
ADV :: ir.Options{fragment = .Advanced}

// ---------------------------------------------------------------- helpers

Rng :: struct {
    s: u64,
}

next :: proc(r: ^Rng) -> u64 {
    r.s ~= r.s << 13
    r.s ~= r.s >> 7
    r.s ~= r.s << 17
    return r.s
}

vi :: proc(x: $T) -> ir.Value {
    return ir.value_int(i128(x))
}

varr :: proc(vals: ..ir.Value) -> ir.Value {
    return ir.value_array(vals, context.temp_allocator)
}

vstruct :: proc(vals: ..ir.Value) -> ir.Value {
    return ir.value_struct(vals, context.temp_allocator)
}

load_adv :: proc(t: ^testing.T, rel: string) -> ^ir.Module {
    m := ir.load_path(strings.concatenate({ROOT, rel}, context.temp_allocator), ADV)
    for d in m.diags {
        testing.expectf(t, false, "unexpected diagnostic: %s", ir.format_diagnostic(d))
    }
    return m
}

load_src :: proc(t: ^testing.T, src: string) -> ^ir.Module {
    m := ir.load_source("t.odin", src, ADV)
    for d in m.diags {
        testing.expectf(t, false, "unexpected diagnostic: %s", ir.format_diagnostic(d))
    }
    return m
}

call :: proc(t: ^testing.T, m: ^ir.Module, name: string, state: ^ir.Value, args: ..ir.Value) -> (ir.Value, ir.Fault_Kind) {
    ret, f, ok := ir.call_proc(m, name, state, args, context.temp_allocator)
    testing.expectf(t, ok, "call of %s was refused", name)
    return ret, f.kind
}

expect_fault :: proc(t: ^testing.T, got, want: ir.Fault_Kind, what: string, loc := #caller_location) {
    testing.expectf(t, got == want, "%s: fault %v, expected %v", what, got, want, loc = loc)
}

// ---------------------------------------------------------------- 01_fixed_arrays

grid_val :: proc(g: fa.Grid) -> ir.Value {
    rows: [2]ir.Value
    for r in 0 ..< 2 {
        cols: [3]ir.Value
        for c in 0 ..< 3 {
            cols[c] = vi(g.cells[r][c])
        }
        rows[r] = varr(..cols[:])
    }
    tot: [2]ir.Value
    for r in 0 ..< 2 {
        tot[r] = vi(g.totals[r])
    }
    return vstruct(varr(..rows[:]), varr(..tot[:]))
}

@(test)
test_corpus_01_lowers_and_core_rejects :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/01_fixed_arrays")
    defer ir.destroy_module(m)
    testing.expect_value(t, len(m.procs), 3)
    testing.expect_value(t, len(m.structs), 1)
    testing.expect_value(t, ir.type_string(m.structs[0].fields[0].type), "[2][3]i16")
    testing.expect_value(t, ir.type_string(m.structs[0].fields[1].type), "[2]i32")

    // the core fragment keeps rejecting arrays exactly where it did
    core := ir.load_path(strings.concatenate({ROOT, "tests/parity_native/packages/01_fixed_arrays"}, context.temp_allocator))
    defer ir.destroy_module(core)
    testing.expect_value(t, len(core.diags), 2)
    for d in core.diags {
        testing.expect_value(t, d.code, ir.Diag_Code.E_ARRAY)
    }
}

@(test)
test_corpus_01_documented_vectors :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/01_fixed_arrays")
    defer ir.destroy_module(m)
    base := fa.Grid{cells = {{1, -2, 3}, {100, 200, -300}}, totals = {2, 0}}
    v, f := call(t, m, "grid_get", nil, grid_val(base), vi(0), vi(0))
    expect_fault(t, f, .None, "grid_get 0 0")
    testing.expect_value(t, v.i, 1)
    v, f = call(t, m, "grid_get", nil, grid_val(base), vi(1), vi(2))
    testing.expect_value(t, v.i, -300)
    _, f = call(t, m, "grid_get", nil, grid_val(base), vi(2), vi(0))
    expect_fault(t, f, .Index_OOB, "row 2")
    _, f = call(t, m, "grid_get", nil, grid_val(base), vi(0), vi(3))
    expect_fault(t, f, .Index_OOB, "col 3")

    // the runner's sequence, state after each step equals the native result
    g := base
    st := grid_val(g)
    steps := [?]struct {
        r, c: u32,
        d:    i16,
    }{{0, 1, 5}, {1, 2, -700}, {1, 0, 32667}}
    for s in steps {
        _, f = call(t, m, "grid_add_cell", &st, vi(s.r), vi(s.c), vi(s.d))
        expect_fault(t, f, .None, "add")
        fa.grid_add_cell(&g, s.r, s.c, s.d)
        testing.expect(t, ir.values_equal(st, grid_val(g)), "state differs from native after add")
        for r in 0 ..< 2 { // invariant totals[r] == sum(cells[r])
            testing.expect_value(t, st.fields[1].elems[r].i, i128(g.cells[r][0]) + i128(g.cells[r][1]) + i128(g.cells[r][2]) + i128(base.totals[r]) - i128(base.cells[r][0]) - i128(base.cells[r][1]) - i128(base.cells[r][2]))
        }
    }
    // (1,1) + 32600 overflows i16: Overflow, state untouched
    before := grid_val(g)
    st2 := grid_val(g)
    _, f = call(t, m, "grid_add_cell", &st2, vi(1), vi(1), vi(32600))
    expect_fault(t, f, .Overflow, "add overflow")
    testing.expect(t, ir.values_equal(st2, before), "faulting add must leave the state untouched")

    _, f = call(t, m, "grid_zero", &st)
    expect_fault(t, f, .None, "zero")
    fa.grid_zero(&g)
    testing.expect(t, ir.values_equal(st, grid_val(g)), "zero differs from native")
    testing.expect(t, ir.values_equal(st, grid_val(fa.Grid{})), "zero is not the zero grid")
}

@(test)
test_corpus_01_differential :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/01_fixed_arrays")
    defer ir.destroy_module(m)
    rng := Rng{0x9E3779B97F4A7C15}
    for _ in 0 ..< 3000 {
        g: fa.Grid
        for r in 0 ..< 2 {
            for c in 0 ..< 3 {
                g.cells[r][c] = i16(next(&rng))
            }
            g.totals[r] = i32(next(&rng))
        }
        r := u32(next(&rng) % 3)
        c := u32(next(&rng) % 4)
        d := i16(next(&rng))
        if next(&rng) % 4 == 0 { // push toward the i16 limits
            d = i16(32767 - next(&rng) % 8)
        }
        in_bounds := r < 2 && c < 3

        v, f := call(t, m, "grid_get", nil, grid_val(g), vi(r), vi(c))
        if in_bounds {
            expect_fault(t, f, .None, "grid_get")
            testing.expect_value(t, v.i, i128(fa.grid_get(g, r, c)))
        } else {
            expect_fault(t, f, .Index_OOB, "grid_get oob")
        }

        st := grid_val(g)
        _, f = call(t, m, "grid_add_cell", &st, vi(r), vi(c), vi(d))
        if !in_bounds {
            expect_fault(t, f, .Index_OOB, "add oob")
            testing.expect(t, ir.values_equal(st, grid_val(g)), "oob add changed the state")
            continue
        }
        nc := i64(g.cells[r][c]) + i64(d)
        nt := i64(g.totals[r]) + i64(d)
        overflow := nc < i64(min(i16)) || nc > i64(max(i16)) || nt < i64(min(i32)) || nt > i64(max(i32))
        if overflow {
            expect_fault(t, f, .Overflow, "add overflow")
            testing.expect(t, ir.values_equal(st, grid_val(g)), "overflowing add changed the state")
        } else {
            expect_fault(t, f, .None, "add")
            g2 := g
            fa.grid_add_cell(&g2, r, c, d)
            testing.expect(t, ir.values_equal(st, grid_val(g2)), "add differs from native")
        }
    }
}

// ---------------------------------------------------------------- 02_slices

buf_val :: proc(b: sl.Buf) -> ir.Value {
    es: [6]ir.Value
    for i in 0 ..< 6 {
        es[i] = vi(b.data[i])
    }
    return vstruct(varr(..es[:]))
}

@(test)
test_corpus_02_lowers_and_classifies_slices :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/02_slices")
    defer ir.destroy_module(m)
    testing.expect_value(t, len(m.procs), 4)
    testing.expect(t, !ir.find_proc(m, "slice_sum").locals[0].mutates, "slice_sum only reads xs")
    testing.expect(t, ir.find_proc(m, "slice_clamp_mut").locals[0].mutates, "slice_clamp_mut writes xs")
    testing.expect_value(t, ir.type_string(ir.find_proc(m, "slice_sum").locals[0].type), "[]u32")
    core := ir.load_path(strings.concatenate({ROOT, "tests/parity_native/packages/02_slices"}, context.temp_allocator))
    defer ir.destroy_module(core)
    testing.expect(t, !ir.module_ok(core), "the core fragment must keep rejecting this package")
    testing.expect_value(t, core.diags[0].code, ir.Diag_Code.E_IMPORT)
}

@(test)
test_corpus_02_documented_vectors :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/02_slices")
    defer ir.destroy_module(m)
    base := sl.Buf{data = {5, 50, 7, 70, 9, 90}}
    v, f := call(t, m, "window_sum", nil, buf_val(base), vi(0), vi(6))
    testing.expect_value(t, v.i, 231)
    v, f = call(t, m, "window_sum", nil, buf_val(base), vi(2), vi(4))
    testing.expect_value(t, v.i, 77)
    v, f = call(t, m, "window_sum", nil, buf_val(base), vi(3), vi(3))
    testing.expect_value(t, v.i, 0)
    expect_fault(t, f, .None, "empty window")

    st := buf_val(base)
    _, f = call(t, m, "clamp_window", &st, vi(1), vi(5), vi(10))
    expect_fault(t, f, .None, "clamp")
    testing.expect(t, ir.values_equal(st, buf_val(sl.Buf{data = {5, 10, 7, 10, 9, 90}})), "clamp(1,5,10)")
    // faults leave the state untouched
    for bad in ([?][2]u32{{3, 2}, {0, 7}, {7, 7}}) {
        st2 := buf_val(base)
        _, f = call(t, m, "clamp_window", &st2, vi(bad[0]), vi(bad[1]), vi(10))
        expect_fault(t, f, .Slice_OOB, "clamp bounds")
        testing.expect(t, ir.values_equal(st2, buf_val(base)), "faulting clamp changed the state")
        _, f = call(t, m, "window_sum", nil, buf_val(base), vi(bad[0]), vi(bad[1]))
        expect_fault(t, f, .Slice_OOB, "window_sum bounds")
    }

    // a slice parameter is a view: the write is visible to its owner
    data := varr(vi(5), vi(50), vi(7), vi(70), vi(9), vi(90))
    _, f = call(t, m, "slice_clamp_mut", nil, ir.value_slice(data.elems[1:5]), vi(10))
    expect_fault(t, f, .None, "slice_clamp_mut")
    want := varr(vi(5), vi(10), vi(7), vi(10), vi(9), vi(90))
    testing.expect(t, ir.values_equal(data, want), "the caller's array was not updated through the slice")
    xs := varr(vi(4), vi(5), vi(6))
    v, f = call(t, m, "slice_sum", nil, ir.value_slice(xs.elems[:]))
    testing.expect_value(t, v.i, 15)
    v, f = call(t, m, "slice_sum", nil, ir.value_slice(xs.elems[:0]))
    testing.expect_value(t, v.i, 0)
}

@(test)
test_corpus_02_differential :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/parity_native/packages/02_slices")
    defer ir.destroy_module(m)
    rng := Rng{0xD1B54A32D192ED03}
    for _ in 0 ..< 3000 {
        b: sl.Buf
        for i in 0 ..< 6 {
            b.data[i] = u32(next(&rng) % 1_000_000)
        }
        lo := u32(next(&rng) % 8)
        hi := u32(next(&rng) % 8)
        cap := u32(next(&rng) % 1_000_000)
        valid := lo <= hi && hi <= 6

        v, f := call(t, m, "window_sum", nil, buf_val(b), vi(lo), vi(hi))
        st := buf_val(b)
        _, f2 := call(t, m, "clamp_window", &st, vi(lo), vi(hi), vi(cap))
        if valid {
            expect_fault(t, f, .None, "window_sum")
            testing.expect_value(t, v.i, i128(sl.window_sum(b, lo, hi)))
            expect_fault(t, f2, .None, "clamp_window")
            b2 := b
            sl.clamp_window(&b2, lo, hi, cap)
            testing.expect(t, ir.values_equal(st, buf_val(b2)), "clamp_window differs from native")
        } else {
            expect_fault(t, f, .Slice_OOB, "window_sum")
            expect_fault(t, f2, .Slice_OOB, "clamp_window")
            testing.expect(t, ir.values_equal(st, buf_val(b)), "faulting clamp_window changed the state")
        }
    }
}

// ---------------------------------------------------------------- valid corpus package

mat_val :: proc(mt: ar.Mat) -> ir.Value {
    rows: [2]ir.Value
    for r in 0 ..< 2 {
        rows[r] = varr(vi(mt.rows[r][0]), vi(mt.rows[r][1]), vi(mt.rows[r][2]))
    }
    pairs: [2]ir.Value
    for i in 0 ..< 2 {
        pairs[i] = vstruct(vi(mt.pairs[i].a), vi(mt.pairs[i].b))
    }
    flags: [4]ir.Value
    for i in 0 ..< 4 {
        flags[i] = ir.value_bool(mt.flags[i])
    }
    return vstruct(varr(..rows[:]), varr(..pairs[:]), varr(..flags[:]))
}

random_mat :: proc(rng: ^Rng, small: bool) -> (mt: ar.Mat) {
    for r in 0 ..< 2 {
        for c in 0 ..< 3 {
            mt.rows[r][c] = u8(next(rng)) % (100 if small else 255)
        }
    }
    for i in 0 ..< 2 {
        mt.pairs[i] = {u8(next(rng)), u8(next(rng))}
    }
    for i in 0 ..< 4 {
        mt.flags[i] = next(rng) % 2 == 0
    }
    return
}

@(test)
test_valid_package_lowers :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/adv_corpus/stage10/valid/arrays")
    defer ir.destroy_module(m)
    testing.expect(t, ir.find_proc(m, "fill").locals[0].mutates, "fill writes xs")
    testing.expect(t, ir.find_proc(m, "fill_tail").locals[0].mutates, "fill_tail passes xs on to fill (fixed point)")
    testing.expect(t, !ir.find_proc(m, "tail_total").locals[0].mutates, "tail_total only reads")
    testing.expect_value(t, ir.type_string(ir.find_proc(m, "make_row").result), "[3]u8")
    // determinism and the schema markers
    a := ir.module_to_json(m, context.temp_allocator)
    b := ir.module_to_json(m, context.temp_allocator)
    testing.expect(t, a == b, "JSON is not deterministic")
    testing.expect(t, strings.contains(a, `"fragment": "advanced"`), "missing fragment marker")
    testing.expect(t, strings.contains(a, `"mutates": true`), "missing mutates marker")
    testing.expect(t, strings.contains(a, `"Index_Bounds"`), "missing index guard")
    testing.expect(t, strings.contains(a, `"stmt": "for"`), "missing loop")
    testing.expect(t, strings.contains(a, `"name": "_idx"`), "bump_via must bind its index once")
}

@(test)
test_valid_package_differential :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/adv_corpus/stage10/valid/arrays")
    defer ir.destroy_module(m)
    rng := Rng{0xA24BAED4963EE407}
    for _ in 0 ..< 1500 {
        mt := random_mat(&rng, false)
        r := u32(next(&rng) % 3)
        c := u32(next(&rng) % 4)
        v := u8(next(&rng))

        // mat_get / mat_set
        got, f := call(t, m, "mat_get", nil, mat_val(mt), vi(r), vi(c))
        st := mat_val(mt)
        _, f2 := call(t, m, "mat_set", &st, vi(r), vi(c), vi(v))
        if r < 2 && c < 3 {
            expect_fault(t, f, .None, "mat_get")
            testing.expect_value(t, got.i, i128(ar.mat_get(mt, r, c)))
            expect_fault(t, f2, .None, "mat_set")
            m2 := mt
            ar.mat_set(&m2, r, c, v)
            testing.expect(t, ir.values_equal(st, mat_val(m2)), "mat_set differs from native")
        } else {
            expect_fault(t, f, .Index_OOB, "mat_get oob")
            expect_fault(t, f2, .Index_OOB, "mat_set oob")
            testing.expect(t, ir.values_equal(st, mat_val(mt)), "oob mat_set changed the state")
        }

        // pair_bump: element-of-array then field, with overflow
        pi := u8(next(&rng) % 3)
        st = mat_val(mt)
        _, f = call(t, m, "pair_bump", &st, vi(pi))
        if pi >= 2 {
            expect_fault(t, f, .Index_OOB, "pair_bump oob")
        } else {
            na := int(mt.pairs[pi].a) + 1
            nb := int(mt.pairs[pi].b) + na
            if na > 255 || nb > 255 {
                expect_fault(t, f, .Overflow, "pair_bump overflow")
                testing.expect(t, ir.values_equal(st, mat_val(mt)), "overflowing pair_bump changed the state")
            } else {
                expect_fault(t, f, .None, "pair_bump")
                m2 := mt
                ar.pair_bump(&m2, pi)
                testing.expect(t, ir.values_equal(st, mat_val(m2)), "pair_bump differs from native")
            }
        }

        // flag_toggle with a signed index
        fi := i32(next(&rng) % 8) - 2
        st = mat_val(mt)
        _, f = call(t, m, "flag_toggle", &st, vi(fi))
        if fi >= 0 && fi < 4 {
            expect_fault(t, f, .None, "flag_toggle")
            m2 := mt
            ar.flag_toggle(&m2, fi)
            testing.expect(t, ir.values_equal(st, mat_val(m2)), "flag_toggle differs from native")
        } else {
            expect_fault(t, f, .Index_OOB, "flag_toggle oob")
        }

        // value semantics of copies
        got, f = call(t, m, "copy_semantics", nil, mat_val(mt))
        total := int(mt.rows[0][0]) + int(mt.rows[1][2]) + 2
        if total > 255 {
            expect_fault(t, f, .Overflow, "copy_semantics overflow")
        } else {
            expect_fault(t, f, .None, "copy_semantics")
            testing.expect_value(t, got.i, i128(ar.copy_semantics(mt)))
            testing.expect_value(t, got.i, i128(total))
        }

        // fill_row writes through a slice of a row of the state
        row := u32(next(&rng) % 3)
        st = mat_val(mt)
        _, f = call(t, m, "fill_row", &st, vi(row), vi(v))
        if row < 2 {
            expect_fault(t, f, .None, "fill_row")
            m2 := mt
            ar.fill_row(&m2, row, v)
            testing.expect(t, ir.values_equal(st, mat_val(m2)), "fill_row differs from native")
        } else {
            expect_fault(t, f, .Index_OOB, "fill_row oob")
            testing.expect(t, ir.values_equal(st, mat_val(mt)), "oob fill_row changed the state")
        }

        // bump_via: the index (idx3(i)) is computed once; the cell may overflow
        bi := u32(next(&rng) % 10)
        st = mat_val(mt)
        _, f = call(t, m, "bump_via", &st, vi(bi))
        if mt.rows[0][bi % 3] == 255 {
            expect_fault(t, f, .Overflow, "bump_via overflow")
        } else {
            expect_fault(t, f, .None, "bump_via")
            m2 := mt
            ar.bump_via(&m2, bi)
            testing.expect(t, ir.values_equal(st, mat_val(m2)), "bump_via differs from native")
        }

        // row_sum / partial_lit / pick
        a8 := u8(next(&rng))
        got, f = call(t, m, "row_sum", nil, vi(a8))
        if a8 >= 254 {
            expect_fault(t, f, .Overflow, "row_sum overflow")
        } else {
            testing.expect_value(t, got.i, i128(ar.row_sum(a8)))
        }
        got, f = call(t, m, "partial_lit", nil, vi(a8))
        testing.expect_value(t, got.i, i128(ar.partial_lit(a8)))
        pk := u32(next(&rng) % 4)
        got, f = call(t, m, "pick", nil, vi(pk))
        if pk < 2 {
            testing.expect_value(t, got.i, i128(ar.pick(pk)))
        } else {
            expect_fault(t, f, .Index_OOB, "pick oob")
        }
    }
    got, f := call(t, m, "zero_len", nil)
    expect_fault(t, f, .None, "zero_len")
    testing.expect_value(t, got.i, i128(ar.zero_len()))
}

@(test)
test_valid_package_loops_and_slices :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/adv_corpus/stage10/valid/arrays")
    defer ir.destroy_module(m)
    rng := Rng{0xC2B2AE3D27D4EB4F}
    for _ in 0 ..< 800 {
        a: [4]u8
        for i in 0 ..< 4 {
            a[i] = u8(next(&rng) % 50)
        }
        av := varr(vi(a[0]), vi(a[1]), vi(a[2]), vi(a[3]))
        n := u8(next(&rng) % 7)

        // range loop `for i in u8(0) ..< n` over a[i]
        got, f := call(t, m, "sum_range", nil, av, vi(n))
        if n <= 4 {
            expect_fault(t, f, .None, "sum_range")
            testing.expect_value(t, got.i, i128(ar.sum_range(a, n)))
        } else {
            expect_fault(t, f, .Index_OOB, "sum_range runs past the array")
        }

        // while loop with an early return
        x := a[next(&rng) % 4] if next(&rng) % 3 != 0 else u8(next(&rng))
        got, f = call(t, m, "find_first", nil, av, vi(x))
        expect_fault(t, f, .None, "find_first")
        testing.expect_value(t, got.i, i128(ar.find_first(a, x)))

        // slices of a caller-owned array
        buf: [5]u8
        for i in 0 ..< 5 {
            buf[i] = u8(next(&rng) % 100)
        }
        mk :: proc(b: [5]u8) -> ir.Value {
            return varr(vi(b[0]), vi(b[1]), vi(b[2]), vi(b[3]), vi(b[4]))
        }
        bv := mk(buf)
        from := u32(next(&rng) % 8)
        got, f = call(t, m, "tail_total", nil, ir.value_slice(bv.elems[:]), vi(from))
        gh, fh := call(t, m, "head_total", nil, ir.value_slice(bv.elems[:]), vi(from))
        if from <= 5 {
            expect_fault(t, f, .None, "tail_total")
            testing.expect_value(t, got.i, i128(ar.tail_total(buf[:], from)))
            expect_fault(t, fh, .None, "head_total")
            testing.expect_value(t, gh.i, i128(ar.head_total(buf[:], from)))
        } else {
            expect_fault(t, f, .Slice_OOB, "tail_total oob")
            expect_fault(t, fh, .Slice_OOB, "head_total oob")
        }

        // write-back through two levels of slice parameters
        fv := u8(next(&rng))
        bv = mk(buf)
        _, f = call(t, m, "fill_tail", nil, ir.value_slice(bv.elems[:]), vi(from), vi(fv))
        if from <= 5 {
            expect_fault(t, f, .None, "fill_tail")
            b2 := buf
            ar.fill_tail(b2[:], from, fv)
            testing.expect(t, ir.values_equal(bv, mk(b2)), "fill_tail differs from native")
        } else {
            expect_fault(t, f, .Slice_OOB, "fill_tail oob")
            testing.expect(t, ir.values_equal(bv, mk(buf)), "oob fill_tail wrote something")
        }
    }
}

@(test)
test_len_conversion_boundary :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/adv_corpus/stage10/valid/arrays")
    defer ir.destroy_module(m)
    for n in ([?]int{0, 1, 254, 255, 256}) {
        elems := make([]ir.Value, n, context.temp_allocator)
        got, f := call(t, m, "len_u8", nil, ir.value_slice(elems))
        if n <= 255 {
            expect_fault(t, f, .None, "len_u8")
            testing.expect_value(t, got.i, i128(n))
        } else {
            expect_fault(t, f, .Len_Overflow, "len_u8 of 256 elements")
        }
    }
}

@(test)
test_loop_termination_faults :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/adv_corpus/stage10/valid/arrays")
    defer ir.destroy_module(m)
    for n in 0 ..< 12 { // spec.bound(8): the 9th iteration is refused
        got, f := call(t, m, "bounded_count", nil, vi(n))
        if n <= 8 {
            expect_fault(t, f, .None, "bounded_count")
            testing.expect_value(t, got.i, i128(n))
            testing.expect_value(t, got.i, i128(ar.bounded_count(u32(n))))
        } else {
            expect_fault(t, f, .Bound_Exceeded, "bounded_count past the bound")
        }
    }
    // a measure that does not decrease
    got, f := call(t, m, "stuck", nil, vi(0))
    expect_fault(t, f, .None, "stuck(0) never enters the loop")
    testing.expect_value(t, got.i, 0)
    for n in 1 ..< 4 {
        _, f = call(t, m, "stuck", nil, vi(n))
        expect_fault(t, f, .Measure_Not_Decreasing, "stuck")
    }
    // a signed measure that turns negative
    for n in ([?]i32{5, 3, 2}) {
        got, f = call(t, m, "neg_measure", nil, vi(n))
        expect_fault(t, f, .None, "neg_measure")
        testing.expect_value(t, got.i, i128(ar.neg_measure(n)))
    }
    for n in ([?]i32{1, 0, -3}) {
        _, f = call(t, m, "neg_measure", nil, vi(n))
        expect_fault(t, f, .Measure_Negative, "neg_measure")
    }
}

// ---------------------------------------------------------------- boundaries

BOUNDARY_SRC :: `package t

get :: proc(a: [4]u8, i: i32) -> u8 { return a[i] }
sub :: proc(a: [4]u8, lo, hi: u32) -> u32 { return u32(len(a[lo:hi])) }
head :: proc(a: [4]u8, hi: u32) -> u32 { return u32(len(a[:hi])) }
tail :: proc(a: [4]u8, lo: u32) -> u32 { return u32(len(a[lo:])) }
whole :: proc(a: [4]u8) -> u32 { return u32(len(a[:])) }

Inner :: struct { v: [2]u8 }
Outer :: struct { parts: [2]Inner }

copy_depth :: proc(o: Outer) -> u8 {
    c := o
    c.parts[1].v[0] = 9
    return o.parts[1].v[0] + c.parts[1].v[0]
}

set_deep :: proc(o: ^Outer, i, j: u32, x: u8) {
    o.parts[i].v[j] = x
}
`

@(test)
test_index_and_slice_boundaries :: proc(t: ^testing.T) {
    m := load_src(t, BOUNDARY_SRC)
    defer ir.destroy_module(m)
    a := varr(vi(10), vi(20), vi(30), vi(40))

    for i in ([?]i32{-1, 0, 3, 4, 100}) {
        got, f := call(t, m, "get", nil, a, vi(i))
        if i >= 0 && i < 4 {
            expect_fault(t, f, .None, "get")
            testing.expect_value(t, got.i, i128(10 * (i + 1)))
        } else {
            expect_fault(t, f, .Index_OOB, "get")
        }
    }
    Case :: struct {
        lo, hi: u32,
        ok:     bool,
    }
    for cs in ([?]Case{{0, 0, true}, {4, 4, true}, {0, 4, true}, {1, 3, true}, {3, 2, false}, {2, 5, false}, {5, 5, false}, {0, 5, false}}) {
        got, f := call(t, m, "sub", nil, a, vi(cs.lo), vi(cs.hi))
        if cs.ok {
            expect_fault(t, f, .None, "sub")
            testing.expect_value(t, got.i, i128(cs.hi - cs.lo))
        } else {
            expect_fault(t, f, .Slice_OOB, "sub")
        }
    }
    got, f := call(t, m, "head", nil, a, vi(4))
    testing.expect_value(t, got.i, 4)
    _, f = call(t, m, "head", nil, a, vi(5))
    expect_fault(t, f, .Slice_OOB, "head 5")
    got, f = call(t, m, "tail", nil, a, vi(4))
    expect_fault(t, f, .None, "tail 4")
    testing.expect_value(t, got.i, 0)
    _, f = call(t, m, "tail", nil, a, vi(5))
    expect_fault(t, f, .Slice_OOB, "tail 5")
    got, f = call(t, m, "whole", nil, a)
    testing.expect_value(t, got.i, 4)

    // nested value copies and nested updates
    zero := vstruct(varr(vstruct(varr(vi(0), vi(0))), vstruct(varr(vi(0), vi(0)))))
    got, f = call(t, m, "copy_depth", nil, zero)
    expect_fault(t, f, .None, "copy_depth")
    testing.expect_value(t, got.i, 9) // the original is untouched: 0 + 9
    st := zero
    st = ir.clone_value(zero, context.temp_allocator)
    _, f = call(t, m, "set_deep", &st, vi(1), vi(1), vi(7))
    expect_fault(t, f, .None, "set_deep")
    testing.expect_value(t, st.fields[0].elems[1].fields[0].elems[1].i, 7)
    testing.expect_value(t, st.fields[0].elems[0].fields[0].elems[1].i, 0)
    _, f = call(t, m, "set_deep", &st, vi(2), vi(0), vi(1))
    expect_fault(t, f, .Index_OOB, "set_deep outer")
    _, f = call(t, m, "set_deep", &st, vi(0), vi(2), vi(1))
    expect_fault(t, f, .Index_OOB, "set_deep inner")
}

@(test)
test_obligations_name_the_new_guards :: proc(t: ^testing.T) {
    m := load_src(t, BOUNDARY_SRC)
    defer ir.destroy_module(m)
    kinds := map[ir.Obligation_Kind]int{}
    defer delete(kinds)
    for ob in ir.collect_obligations(m, context.temp_allocator) {
        kinds[ob.kind] += 1
    }
    testing.expect(t, kinds[.Index_In_Bounds] >= 5, "index reads and writes carry Index_In_Bounds")
    testing.expect_value(t, kinds[.Slice_In_Bounds], 4)
    testing.expect_value(t, kinds[.Len_In_Range], 4)
}

@(test)
test_rejection_corpus_with_positions :: proc(t: ^testing.T) {
    // The tests/adv_corpus rejections are checked file by file by tests/adv_stage10.py;
    // this test pins the diagnostics of a few inline sources through the library API.
    Case :: struct {
        src:      string,
        expected: []string,
    }
    cases := []Case{
        {"package t\nf :: proc() { a: [0]u8 }\n", {"E_ARRAY_LEN 2:19"}},
        {"package t\nf :: proc() { a: [257]u8 }\n", {"E_ARRAY_LEN 2:19"}},
        {"package t\nf :: proc(xs: []u8) -> u32 { return len(xs) }\n", {"E_TYPE_MISMATCH 2:37"}},
        {"package t\nS :: struct { xs: []u8 }\n", {"E_SLICE_FIELD 2:19"}},
        {"package t\nf :: proc(xs: []u8) { t := xs }\n", {"E_SLICE 2:23"}},
    }
    for cs in cases {
        m := ir.load_source("t.odin", cs.src, ADV)
        defer ir.destroy_module(m)
        got := make([]string, len(m.diags), context.temp_allocator)
        for d, i in m.diags {
            got[i] = fmt.tprintf("%v %d:%d", d.code, d.span.start_line, d.span.start_col)
        }
        testing.expectf(t, slice.equal(got, cs.expected), "source %q: diagnostics %v, expected %v", cs.src, got, cs.expected)
    }
}

@(test)
test_no_leaks_on_advanced_modules :: proc(t: ^testing.T) {
    // load and destroy under the tracking allocator the test runner installs
    for _ in 0 ..< 20 {
        m := ir.load_path(strings.concatenate({ROOT, "tests/adv_corpus/stage10/valid/arrays"}, context.temp_allocator), ADV)
        _ = ir.module_to_json(m, context.temp_allocator)
        ir.destroy_module(m)
    }
}
