package adv_tests

// Stage 12 tests: concrete monomorphization of parametric structs and polymorphic procedures, through the
// real frontend (core:odin/parser) on tests/parity_native/packages/07_generics_monomorph and the stage 12 corpus.
// The IR evaluator is compared with the natively compiled packages, the instances are checked for their
// deterministic names and provenance, and every unsupported or ambiguous case is rejected with its exact
// code and position. Mutated copies of the corpus source must each change the outcome.
//
// Run with (see tests/adv_stage12.py):
//   odin test ir/adv_tests -collection:raven=tests/parity_native -collection:advc=tests/adv_corpus \
//        -custom-attribute:raven_checked,raven_wrap -define:RAVEN_RUNTIME_CHECKS=true

import ir ".."
import gn "advc:stage12/valid/generics"
import gm "raven:packages/07_generics_monomorph"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

PKG07 :: "tests/parity_native/packages/07_generics_monomorph"
SRC07 :: PKG07 + "/generics_monomorph.odin"

buf4_val :: proc(b: gm.Buf4_U32) -> ir.Value {
    es: [4]ir.Value
    for x, i in b.data {
        es[i] = vi(x)
    }
    return vstruct(varr(..es[:]), vi(b.count))
}

buf3_val :: proc(b: gm.Buf3_I16) -> ir.Value {
    es: [3]ir.Value
    for x, i in b.data {
        es[i] = vi(x)
    }
    return vstruct(varr(..es[:]), vi(b.count))
}

// the same, from raw numbers (the native struct is not needed for hand written states)
buf_raw :: proc(data: []i128, count: u32) -> ir.Value {
    es := make([]ir.Value, len(data), context.temp_allocator)
    for x, i in data {
        es[i] = ir.value_int(x)
    }
    return vstruct(varr(..es), vi(count))
}

os_read :: proc(path: string) -> (data: string, failed: bool) {
    bytes, err := os.read_entire_file_from_path(path, context.temp_allocator)
    return string(bytes), err != nil
}

diag_list :: proc(m: ^ir.Module) -> []string {
    got := make([]string, len(m.diags), context.temp_allocator)
    for d, i in m.diags {
        got[i] = fmt.tprintf("%v %d:%d", d.code, d.span.start_line, d.span.start_col)
    }
    slice.sort(got)
    return got
}

// ---------------------------------------------------------------- corpus 07: instances and provenance

@(test)
test_corpus_07_instances_have_deterministic_names_and_provenance :: proc(t: ^testing.T) {
    m := load_adv(t, PKG07)
    defer ir.destroy_module(m)
    // two concrete structs, mangled by origin and arguments, in dependency order
    testing.expect_value(t, len(m.structs), 2)
    testing.expect_value(t, m.structs[0].name, "Bounded_Buf__u32__4")
    testing.expect_value(t, m.structs[1].name, "Bounded_Buf__i16__3")
    for s, i in m.structs {
        testing.expect_value(t, s.mono.origin, "Bounded_Buf")
        testing.expect(t, slice.equal(s.mono.params, []string{"T", "N"}), "struct parameter names")
        testing.expect(t, s.mono.site.start_line > 0, "instantiation site recorded")
        _ = i
    }
    testing.expect(t, slice.equal(m.structs[0].mono.args, []string{"u32", "4"}), "Buf4_U32 arguments")
    testing.expect(t, slice.equal(m.structs[1].mono.args, []string{"i16", "3"}), "Buf3_I16 arguments")
    testing.expect_value(t, ir.type_string(m.structs[0].fields[0].type), "[4]u32")
    testing.expect_value(t, ir.type_string(m.structs[1].fields[0].type), "[3]i16")

    // 6 ordinary entry points + 6 instances: 2 clamp_t, 2 buf_push, 2 buf_total
    testing.expect_value(t, len(m.procs), 12)
    want := []struct {
        name, origin: string,
        args:         []string,
    }{
        {"clamp_t__u32", "clamp_t", {"u32"}},
        {"clamp_t__i16", "clamp_t", {"i16"}},
        {"buf_push__u32__4", "buf_push", {"u32", "4"}},
        {"buf_push__i16__3", "buf_push", {"i16", "3"}},
        {"buf_total__u32__4", "buf_total", {"u32", "4"}},
        {"buf_total__i16__3", "buf_total", {"i16", "3"}},
    }
    for w in want {
        p := ir.find_proc(m, w.name)
        if !testing.expectf(t, p != nil, "instance %s exists", w.name) {
            continue
        }
        testing.expect_value(t, p.mono.origin, w.origin)
        testing.expect(t, slice.equal(p.mono.args, w.args), "instance arguments")
        testing.expect(t, p.valid && len(p.body) > 0, "instance body lowered")
    }
    // the generics themselves are never lowered
    testing.expect(t, ir.find_proc(m, "clamp_t") == nil && ir.find_proc(m, "buf_push") == nil && ir.find_proc(m, "buf_total") == nil,
        "no procedure carries a generic name")
    // concrete types and per-instance arithmetic widths
    bp := ir.find_proc(m, "buf_push__i16__3")
    testing.expect_value(t, bp.kind, ir.Proc_Kind.State_Update)
    testing.expect_value(t, bp.state_type, "Bounded_Buf__i16__3")
    testing.expect_value(t, bp.locals[bp.param_count - 1].name, "v")
    testing.expect_value(t, ir.type_string(bp.locals[bp.param_count - 1].type), "i16")
    bt := ir.find_proc(m, "buf_total__i16__3")
    testing.expect_value(t, ir.type_string(bt.result), "i16")
    testing.expect_value(t, ir.type_string(ir.find_proc(m, "buf_total__u32__4").result), "u32")
    // the callers call the instances by their concrete names
    pu := ir.find_proc(m, "push_u32")
    testing.expect(t, len(pu.callees) == 1 && pu.callees[0].callee == "buf_push__u32__4", "push_u32 calls buf_push__u32__4")
    pi := ir.find_proc(m, "push_i16")
    testing.expect(t, len(pi.callees) == 1 && pi.callees[0].callee == "buf_push__i16__3", "push_i16 calls buf_push__i16__3")
    // an ordinary procedure carries no provenance
    testing.expect_value(t, ir.find_proc(m, "clamp_u32").mono.origin, "")

    // JSON carries it, deterministically
    j1 := ir.module_to_json(m, context.temp_allocator)
    m2 := load_adv(t, PKG07)
    defer ir.destroy_module(m2)
    j2 := ir.module_to_json(m2, context.temp_allocator)
    testing.expect(t, j1 == j2, "JSON is deterministic")
    testing.expect(t, strings.contains(j1, `"generic_origin": "buf_push"`), "procedure provenance in JSON")
    testing.expect(t, strings.contains(j1, `"generic_origin": "Bounded_Buf"`), "struct provenance in JSON")
    testing.expect(t, strings.contains(j1, `"name": "Bounded_Buf__u32__4"`), "mangled struct name in JSON")

    // the core fragment keeps rejecting polymorphism where it did
    core := ir.load_path(strings.concatenate({ROOT, PKG07}, context.temp_allocator))
    defer ir.destroy_module(core)
    testing.expect(t, len(core.diags) > 0, "the core fragment rejects generics")
    saw := false
    for d in core.diags {
        if d.code == .E_POLYMORPHIC {
            saw = true
        }
        testing.expectf(t, d.code != .E_GENERIC_UNINSTANTIATED && d.code != .E_MONO_CYCLE, "core diagnostic %v", d.code)
    }
    testing.expect(t, saw, "core: E_POLYMORPHIC")
}

// ---------------------------------------------------------------- corpus 07: native differential

@(test)
test_corpus_07_documented_vectors :: proc(t: ^testing.T) {
    m := load_adv(t, PKG07)
    defer ir.destroy_module(m)
    v, f := call(t, m, "clamp_u32", nil, vi(5), vi(10), vi(20))
    expect_fault(t, f, .None, "clamp low")
    testing.expect_value(t, v.i, 10)
    v, _ = call(t, m, "clamp_u32", nil, vi(25), vi(10), vi(20))
    testing.expect_value(t, v.i, 20)
    v, _ = call(t, m, "clamp_i16", nil, vi(-5), vi(-3), vi(3))
    testing.expect_value(t, v.i, -3)
    v, _ = call(t, m, "clamp_i16", nil, vi(32767), vi(-3), vi(3))
    testing.expect_value(t, v.i, 3)

    // the runner's sequences: 3 of 5 values fit the u32 buffer ... exactly 4 do
    st := buf_raw({0, 0, 0, 0}, 0)
    expected := [?]bool{true, true, true, true, false}
    for x, i in ([?]u32{4000000000, 200000000, 7, 9, 11}) {
        v, f = call(t, m, "push_u32", &st, vi(x))
        expect_fault(t, f, .None, "push_u32")
        testing.expectf(t, v.i == (1 if expected[i] else 0), "push %d: %v", x, v.i)
    }
    testing.expect(t, ir.values_equal(st, buf_raw({4000000000, 200000000, 7, 9}, 4)), "buf4 state")
    v, f = call(t, m, "total_u32", nil, buf_raw({4000000000, 200000000, 94967295, 0}, 3))
    expect_fault(t, f, .None, "total_u32 in domain")
    testing.expect_value(t, v.i, 4294967295)

    d := buf_raw({0, 0, 0}, 0)
    for x in ([?]i16{30000, -30000, 123, 5}) {
        _, f = call(t, m, "push_i16", &d, vi(x))
        expect_fault(t, f, .None, "push_i16")
    }
    testing.expect(t, ir.values_equal(d, buf_raw({30000, -30000, 123}, 3)), "buf3 state")
    v, f = call(t, m, "total_i16", nil, d)
    expect_fault(t, f, .None, "total_i16 in domain")
    testing.expect_value(t, v.i, 123)
}

@(test)
test_corpus_07_differential :: proc(t: ^testing.T) {
    m := load_adv(t, PKG07)
    defer ir.destroy_module(m)
    r := Rng{0x0707_0707_0707_0707}
    rand32 :: proc(r: ^Rng) -> u32 {
        switch next(r) % 4 {
        case 0: return u32(next(r) % 5)
        case 1: return max(u32) - u32(next(r) % 3)
        case: return u32(next(r))
        }
    }
    rand16 :: proc(r: ^Rng) -> i16 {
        switch next(r) % 4 {
        case 0: return i16(next(r) % 5) - 2
        case 1: return max(i16) - i16(next(r) % 3)
        case 2: return min(i16) + i16(next(r) % 3)
        case: return i16(next(r))
        }
    }
    for _ in 0 ..< 3000 {
        x, lo, hi := rand32(&r), rand32(&r), rand32(&r)
        v, f := call(t, m, "clamp_u32", nil, vi(x), vi(lo), vi(hi))
        if f != .None || v.i != i128(gm.clamp_u32(x, lo, hi)) {
            testing.expectf(t, false, "clamp_u32 %v %v %v: %v %v", x, lo, hi, f, v.i)
            return
        }
        a, b, c := rand16(&r), rand16(&r), rand16(&r)
        v, f = call(t, m, "clamp_i16", nil, vi(a), vi(b), vi(c))
        if f != .None || v.i != i128(gm.clamp_i16(a, b, c)) {
            testing.expectf(t, false, "clamp_i16 %v %v %v: %v %v", a, b, c, f, v.i)
            return
        }
    }
    for n in 0 ..< 1500 {
        // u32 buffer: up to 7 pushes, then the sum when it cannot overflow u32
        nb: gm.Buf4_U32
        st := buf4_val(nb)
        pushes := int(next(&r) % 8)
        sum: u64
        for _ in 0 ..< pushes {
            x := rand32(&r) if n % 3 != 0 else u32(next(&r) % 1000)
            want := gm.push_u32(&nb, x)
            v, f := call(t, m, "push_u32", &st, vi(x))
            if f != .None || v.i != (1 if want else 0) || !ir.values_equal(st, buf4_val(nb)) {
                testing.expectf(t, false, "push_u32 %v: fault %v ret %v want %v", x, f, v.i, want)
                return
            }
        }
        for i in 0 ..< nb.count {
            sum += u64(nb.data[i])
        }
        v, f := call(t, m, "total_u32", nil, st)
        if sum <= u64(max(u32)) {
            if f != .None || v.i != i128(gm.total_u32(nb)) {
                testing.expectf(t, false, "total_u32 %v: fault %v ret %v", nb, f, v.i)
                return
            }
        } else if f != .Overflow {
            testing.expectf(t, false, "total_u32 %v overflows u32: fault %v", nb, f)
            return
        }
        // i16 buffer
        nd: gm.Buf3_I16
        sd := buf3_val(nd)
        isum: i64
        for _ in 0 ..< int(next(&r) % 6) {
            x := rand16(&r) if n % 3 != 0 else i16(next(&r) % 100) - 50
            want := gm.push_i16(&nd, x)
            v, f = call(t, m, "push_i16", &sd, vi(x))
            if f != .None || v.i != (1 if want else 0) || !ir.values_equal(sd, buf3_val(nd)) {
                testing.expectf(t, false, "push_i16 %v: fault %v ret %v want %v", x, f, v.i, want)
                return
            }
        }
        // the checked i16 sum faults exactly when a prefix sum leaves the i16 range
        in_range := true
        for i in 0 ..< nd.count {
            isum += i64(nd.data[i])
            if isum < i64(min(i16)) || isum > i64(max(i16)) {
                in_range = false
            }
        }
        v, f = call(t, m, "total_i16", nil, sd)
        if in_range {
            if f != .None || v.i != i128(gm.total_i16(nd)) {
                testing.expectf(t, false, "total_i16 %v: fault %v ret %v", nd, f, v.i)
                return
            }
        } else if f != .Overflow {
            testing.expectf(t, false, "total_i16 %v leaves the i16 range: fault %v", nd, f)
            return
        }
    }
}

// Same raw values, different instantiation: the width of T decides.
@(test)
test_corpus_07_width_fidelity_per_instance :: proc(t: ^testing.T) {
    m := load_adv(t, PKG07)
    defer ir.destroy_module(m)
    v, f := call(t, m, "total_u32", nil, buf_raw({30000, 30000, 0, 0}, 2))
    expect_fault(t, f, .None, "u32 sum of 60000")
    testing.expect_value(t, v.i, 60000)
    _, f = call(t, m, "total_i16", nil, buf_raw({30000, 30000, 0}, 2))
    expect_fault(t, f, .Overflow, "the same sum in i16")
    _, f = call(t, m, "total_i16", nil, buf_raw({-30000, -30000, 0}, 2))
    expect_fault(t, f, .Overflow, "negative i16 overflow")
    v, f = call(t, m, "total_i16", nil, buf_raw({32767, -32768, 0}, 2))
    expect_fault(t, f, .None, "i16 extremes")
    testing.expect_value(t, v.i, -1)
    // u32 overflow at its own width
    _, f = call(t, m, "total_u32", nil, buf_raw({4000000000, 4000000000, 0, 0}, 2))
    expect_fault(t, f, .Overflow, "u32 overflow")
    // a full buffer refuses the next value without a fault; the count never exceeds N
    st := buf_raw({1, 2, 3}, 3)
    v, f = call(t, m, "push_i16", &st, vi(9))
    expect_fault(t, f, .None, "push on a full i16 buffer")
    testing.expect_value(t, v.i, 0)
    testing.expect(t, ir.values_equal(st, buf_raw({1, 2, 3}, 3)), "a refused push leaves the buffer alone")
    // an inconsistent count (outside the invariant count <= N) is an index fault, not undefined behaviour
    bad := buf_raw({1, 2, 3}, 4)
    _, f = call(t, m, "total_i16", nil, bad)
    expect_fault(t, f, .Index_OOB, "count > N reads outside the array")
}

// ---------------------------------------------------------------- mutants of the native source

mutant_module :: proc(rel, from, to: string, count := 1) -> ^ir.Module {
    data, err := os_read(strings.concatenate({ROOT, rel}, context.temp_allocator))
    if err {
        return nil
    }
    src, replaced := strings.replace(data, from, to, count, context.temp_allocator)
    if !replaced {
        return nil
    }
    return ir.load_source("t.odin", src, ADV)
}

@(test)
test_corpus_07_mutants_are_detected :: proc(t: ^testing.T) {
    // 1. wrong generic width: the accumulator is u32 for every instance. The i16 instance no longer type
    //    checks; the rejection names the instantiation.
    m := mutant_module(SRC07, "acc: T = 0", "acc: u32 = 0")
    if testing.expect(t, m != nil, "mutation 1 applies") {
        defer ir.destroy_module(m)
        testing.expect(t, !ir.module_ok(m), "a width-truncating generic body is rejected")
        found := false
        for d in m.diags {
            if d.code == .E_TYPE_MISMATCH && strings.contains(d.message, "in instantiation of 'buf_total(i16, 3)'") {
                found = true
            }
        }
        testing.expectf(t, found, "diagnostics must name the instance: %v", diag_list(m))
    }
    // 2. off by one in the capacity guard: the fifth push writes past the end
    m = mutant_module(SRC07, "b.count >= N", "b.count > N")
    if testing.expect(t, m != nil, "mutation 2 applies") {
        defer ir.destroy_module(m)
        testing.expect(t, ir.module_ok(m), "mutant 2 is valid")
        st := buf_raw({1, 2, 3, 4}, 4)
        _, f := call(t, m, "push_u32", &st, vi(5))
        expect_fault(t, f, .Index_OOB, "native returns false here; the mutant indexes data[4]")
    }
    // 3. a different N: the third i16 buffer holds four values and the differential notices
    m = mutant_module(SRC07, "Bounded_Buf(i16, 3)", "Bounded_Buf(i16, 4)")
    if testing.expect(t, m != nil, "mutation 3 applies") {
        defer ir.destroy_module(m)
        testing.expect(t, ir.module_ok(m), "mutant 3 is valid")
        testing.expect_value(t, m.structs[1].name, "Bounded_Buf__i16__4")
        st := buf_raw({1, 2, 3, 0}, 3)
        v, f := call(t, m, "push_i16", &st, vi(9))
        expect_fault(t, f, .None, "push on the larger buffer")
        testing.expect_value(t, v.i, 1) // native: false
    }
    // 4. a too small loop bound inside the generic body
    m = mutant_module(SRC07, "spec.bound(4)", "spec.bound(3)")
    if testing.expect(t, m != nil, "mutation 4 applies") {
        defer ir.destroy_module(m)
        testing.expect(t, ir.module_ok(m), "mutant 4 is valid")
        _, f := call(t, m, "total_u32", nil, buf_raw({1, 2, 3, 4}, 4))
        expect_fault(t, f, .Bound_Exceeded, "four elements need four trips")
        _, f = call(t, m, "total_u32", nil, buf_raw({1, 2, 3, 0}, 3))
        expect_fault(t, f, .None, "three still fit")
    }
    // 5. drop every use of clamp_t: the generic would go unverified
    m = mutant_module(SRC07, "return clamp_t(x, lo, hi)", "return x", 2)
    if testing.expect(t, m != nil, "mutation 5 applies") {
        defer ir.destroy_module(m)
        want := []string{"E_GENERIC_UNINSTANTIATED 17:1"}
        got := diag_list(m)
        testing.expectf(t, len(got) == 1 && strings.has_prefix(got[0], "E_GENERIC_UNINSTANTIATED"), "got %v, want %v", got, want)
    }
    // 6. the instance of an i16 buffer is no longer reached: its entry points vanish with the alias
    m = mutant_module(SRC07, "return buf_push(b, v)", "return false", 2)
    if testing.expect(t, m != nil, "mutation 6 applies") {
        defer ir.destroy_module(m)
        got := diag_list(m)
        testing.expectf(t, len(got) == 1 && strings.has_prefix(got[0], "E_GENERIC_UNINSTANTIATED"), "buf_push unused: %v", got)
    }
}

// ---------------------------------------------------------------- stage 12 valid corpus vs native

pair_u8_val :: proc(p: gn.PU8) -> ir.Value {
    return vstruct(vi(p.first), vi(p.second))
}

pair_mix_val :: proc(p: gn.PMix) -> ir.Value {
    return vstruct(vi(p.first), vi(p.second))
}

arr_val :: proc(xs: [$N]$T) -> ir.Value {
    es: [N]ir.Value
    for x, i in xs {
        es[i] = vi(x)
    }
    return varr(..es[:])
}

@(test)
test_stage12_corpus_instances :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/adv_corpus/stage12/valid/generics")
    defer ir.destroy_module(m)
    names := make([dynamic]string, context.temp_allocator)
    for s in m.structs {
        append(&names, s.name)
    }
    testing.expect(t, slice.equal(names[:], []string{"Pair__u8__u8", "Pair__i16__u32", "Pair__u16__arr3_u16", "Wrapped__u16__3"}),
        "struct instances (nested ones before their users)")
    for want in ([?]string{
        "first_of__u8__u8", "first_of__i16__u32", "second_of__i16__u32", "set_first__u8__u8", "swap_halves__i16__u32",
        "twice__u16", "twice__i8", "add_t__u16", "add_t__i8", "sum_arr__4__u16", "sum_arr__3__i32", "sum_arr__3__u16",
        "len_of__u8", "convert__u8", "bump__5", "bump__7", "pow_t__u8", "pow_t__i32",
    }) {
        testing.expectf(t, ir.find_proc(m, want) != nil, "instance %s", want)
    }
    // one instance per distinct argument list: sum_arr(w.inner.second) and sum4_u16 differ, no duplicates
    seen := make(map[string]bool, context.temp_allocator)
    for p in m.procs {
        testing.expectf(t, !seen[p.name], "duplicate procedure %s", p.name)
        seen[p.name] = true
    }
    testing.expect_value(t, len(m.procs), 34)
    // the recursive generic is recursive per instance, with its own group
    pu := ir.find_proc(m, "pow_t__u8")
    pi := ir.find_proc(m, "pow_t__i32")
    testing.expect(t, pu.is_recursive && pi.is_recursive && pu.scc_id != pi.scc_id, "pow_t instances are separate recursive groups")
    testing.expect_value(t, pu.rec_bound.limit, 8)
    // `[$N]$T` binds N as an untyped constant: the loop over u32(N) has N trips
    sa := ir.find_proc(m, "sum_arr__4__u16")
    loops := top_loops(sa^)
    testing.expect(t, len(loops) == 1 && loops[0].bound.kind == .Static_Range && loops[0].bound.limit == 4, "static range of N trips")
    // explicit compile-time parameters are not runtime parameters
    testing.expect_value(t, ir.find_proc(m, "bump__5").param_count, 1)
    testing.expect_value(t, ir.find_proc(m, "convert__u8").param_count, 1)
    testing.expect_value(t, len(ir.find_bound_gaps(m, context.temp_allocator)), 0)
}

@(test)
test_stage12_corpus_matches_native :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/adv_corpus/stage12/valid/generics")
    defer ir.destroy_module(m)
    r := Rng{0xabcd_ef01_2345_6789}
    for _ in 0 ..< 1500 {
        p8 := gn.PU8{u8(next(&r)), u8(next(&r))}
        pm := gn.PMix{i16(next(&r)), u32(next(&r))}
        v, f := call_chk(t, m, "first_u8", nil, pair_u8_val(p8))
        if f.kind != .None || v.i != i128(gn.first_u8(p8)) {
            testing.expectf(t, false, "first_u8 %v", p8)
            return
        }
        v, f = call_chk(t, m, "first_mix", nil, pair_mix_val(pm))
        if f.kind != .None || v.i != i128(gn.first_mix(pm)) {
            testing.expectf(t, false, "first_mix %v", pm)
            return
        }
        v, f = call_chk(t, m, "second_mix", nil, pair_mix_val(pm))
        if f.kind != .None || v.i != i128(gn.second_mix(pm)) {
            testing.expectf(t, false, "second_mix %v", pm)
            return
        }
        // state updates through the generic ^Pair($A, $B)
        nv := u8(next(&r))
        st := pair_u8_val(p8)
        p8c := p8
        gn.set_u8(&p8c, nv)
        _, f = call_chk(t, m, "set_u8", &st, vi(nv))
        if f.kind != .None || !ir.values_equal(st, pair_u8_val(p8c)) {
            testing.expectf(t, false, "set_u8 %v %v", p8, nv)
            return
        }
        a, b := i16(next(&r)), u32(next(&r))
        stm := pair_mix_val(pm)
        pmc := pm
        want := gn.fill_mix(&pmc, a, b)
        v, f = call_chk(t, m, "fill_mix", &stm, vi(a), vi(b))
        if f.kind != .None || (v.i == 1) != want || !ir.values_equal(stm, pair_mix_val(pmc)) {
            testing.expectf(t, false, "fill_mix %v %v", a, b)
            return
        }
        // generic calling generic; checked arithmetic at the instance's own width
        x16 := u16(next(&r))
        v, f = call_chk(t, m, "twice_u16", nil, vi(x16))
        if x16 <= max(u16) / 2 {
            if f.kind != .None || v.i != i128(gn.twice_u16(x16)) {
                testing.expectf(t, false, "twice_u16 %v", x16)
                return
            }
        } else if f.kind != .Overflow {
            testing.expectf(t, false, "twice_u16 %v must overflow, fault %v", x16, f.kind)
            return
        }
        x8 := i8(next(&r))
        v, f = call_chk(t, m, "twice_i8", nil, vi(x8))
        if x8 >= -64 && x8 <= 63 {
            if f.kind != .None || v.i != i128(gn.twice_i8(x8)) {
                testing.expectf(t, false, "twice_i8 %v", x8)
                return
            }
        } else if f.kind != .Overflow {
            testing.expectf(t, false, "twice_i8 %v must overflow, fault %v", x8, f.kind)
            return
        }
        // [$N]$T
        xs4 := [4]u16{u16(next(&r) % 20000), u16(next(&r) % 20000), u16(next(&r) % 20000), u16(next(&r) % 20000)}
        total := u32(xs4[0]) + u32(xs4[1]) + u32(xs4[2]) + u32(xs4[3])
        v, f = call_chk(t, m, "sum4_u16", nil, arr_val(xs4))
        if total <= u32(max(u16)) {
            if f.kind != .None || v.i != i128(gn.sum4_u16(xs4)) {
                testing.expectf(t, false, "sum4_u16 %v", xs4)
                return
            }
        } else if f.kind != .Overflow {
            testing.expectf(t, false, "sum4_u16 %v must overflow", xs4)
            return
        }
        xs3 := [3]i32{i32(next(&r) % 1000) - 500, i32(next(&r) % 1000) - 500, i32(next(&r))}
        wide := i64(xs3[0]) + i64(xs3[1]) + i64(xs3[2])
        v, f = call_chk(t, m, "sum3_i32", nil, arr_val(xs3))
        if wide >= i64(min(i32)) && wide <= i64(max(i32)) {
            if f.kind != .None || v.i != i128(gn.sum3_i32(xs3)) {
                testing.expectf(t, false, "sum3_i32 %v", xs3)
                return
            }
        } else if f.kind != .Overflow {
            testing.expectf(t, false, "sum3_i32 %v must overflow", xs3)
            return
        }
        // a nested instance: Wrapped(u16, 3) holds Pair(u16, [3]u16)
        w := gn.Wrapped(u16, 3){inner = {first = u16(next(&r)), second = {u16(next(&r) % 1000), u16(next(&r) % 1000), u16(next(&r) % 1000)}}}
        wv := vstruct(vstruct(vi(w.inner.first), arr_val(w.inner.second)))
        v, f = call_chk(t, m, "wrapped_sum", nil, wv)
        if f.kind != .None || v.i != i128(gn.wrapped_sum(w)) {
            testing.expectf(t, false, "wrapped_sum %v", w)
            return
        }
        // []$T
        sl8 := [5]u8{u8(next(&r)), u8(next(&r)), u8(next(&r)), u8(next(&r)), u8(next(&r))}
        lo := int(next(&r) % 3)
        view := sl8[lo:]
        sv := arr_val(sl8)
        v, f = call_chk(t, m, "slice_len", nil, ir.value_slice(sv.elems[lo:]))
        if f.kind != .None || v.i != i128(gn.slice_len(view)) {
            testing.expectf(t, false, "slice_len %v", lo)
            return
        }
        // explicit `$T: typeid`: the conversion truncates, as in Odin
        big := next(&r)
        v, f = call_chk(t, m, "narrow", nil, vi(big))
        if f.kind != .None || v.i != i128(gn.narrow(big)) {
            testing.expectf(t, false, "narrow %v: fault %v ret %v want %v", big, f.kind, v.i, gn.narrow(big))
            return
        }
        // explicit `$N: u32`
        y := u32(next(&r))
        v, f = call_chk(t, m, "bump5", nil, vi(y))
        if y <= max(u32) - 5 {
            if f.kind != .None || v.i != i128(gn.bump5(y)) {
                testing.expectf(t, false, "bump5 %v", y)
                return
            }
        } else if f.kind != .Overflow {
            testing.expectf(t, false, "bump5 %v must overflow", y)
            return
        }
        v, f = call_chk(t, m, "bump7", nil, vi(y))
        if y <= max(u32) - 7 {
            if f.kind != .None || v.i != i128(gn.bump7(y)) {
                testing.expectf(t, false, "bump7 %v", y)
                return
            }
        } else if f.kind != .Overflow {
            testing.expectf(t, false, "bump7 %v must overflow", y)
            return
        }
        // recursive generic
        e := u32(next(&r) % 5)
        bb := u8(next(&r) % 4)
        v, f = call_chk(t, m, "pow_u8", nil, vi(bb), vi(e))
        if f.kind != .None || v.i != i128(gn.pow_u8(bb, e)) {
            testing.expectf(t, false, "pow_u8 %v %v: fault %v", bb, e, f.kind)
            return
        }
        bi := i32(next(&r) % 7) - 3
        v, f = call_chk(t, m, "pow_i32", nil, vi(bi), vi(e))
        if f.kind != .None || v.i != i128(gn.pow_i32(bi, e)) {
            testing.expectf(t, false, "pow_i32 %v %v: fault %v", bi, e, f.kind)
            return
        }
    }
    // faults specific to the generic fragment
    _, f := call_chk(t, m, "pow_u8", nil, vi(2), vi(8)) // 2^8 does not fit u8
    expect_fault(t, f.kind, .Overflow, "pow_u8 overflow")
    v, f2 := call_chk(t, m, "pow_i32", nil, vi(1), vi(8))
    expect_fault(t, f2.kind, .None, "depth 8 fits spec.bound(8)")
    testing.expect_value(t, v.i, 1)
    _, f2 = call_chk(t, m, "pow_i32", nil, vi(1), vi(9))
    expect_fault(t, f2.kind, .Bound_Exceeded, "depth 9 exceeds spec.bound(8)")
    _, f2 = call_chk(t, m, "pow_u8", nil, vi(1), vi(9))
    expect_fault(t, f2.kind, .Bound_Exceeded, "the other instance has its own bound")
}

// ---------------------------------------------------------------- inline sources

@(test)
test_instances_are_shared_and_ordered_deterministically :: proc(t: ^testing.T) {
    src := `package t
Box :: struct($T: typeid) { v: T }
id_t :: proc(x: $T) -> T { return x }
a :: proc(x: u8) -> u8 { return id_t(x) }
b :: proc(x: u8) -> u8 { return id_t(id_t(x)) }
c :: proc(x: u16) -> u16 { return id_t(x) }
d :: proc(x: Box(u8)) -> Box(u8) { return id_t(x) }
e :: proc(x: Box(u16)) -> u16 { return id_t(x).v }
`
    m := load_src(t, src)
    defer ir.destroy_module(m)
    names := make([dynamic]string, context.temp_allocator)
    for p in m.procs {
        append(&names, p.name)
    }
    testing.expect(t, slice.equal(names[:], []string{"a", "b", "c", "d", "e", "id_t__u8", "id_t__u16", "id_t__Box__u8", "id_t__Box__u16"}),
        "one instance per argument list, in order of first use")
    for p in m.procs {
        if p.mono.origin != "" {
            testing.expect_value(t, p.mono.origin, "id_t")
        }
    }
    testing.expect_value(t, m.structs[0].name, "Box__u8")
    testing.expect_value(t, m.structs[1].name, "Box__u16")
    // evaluation through two levels of instance
    v, f := call(t, m, "b", nil, vi(7))
    expect_fault(t, f, .None, "b")
    testing.expect_value(t, v.i, 7)
    v, _ = call(t, m, "e", nil, vstruct(vi(65535)))
    testing.expect_value(t, v.i, 65535)
}

@(test)
test_negative_constant_arguments_mangle_without_a_sign :: proc(t: ^testing.T) {
    src := `package t
Shift :: struct($K: i8) { v: i8 }
neg :: proc() -> i8 {
    s: Shift(-3)
    pos: Shift(3)
    return s.v + pos.v
}
`
    m := load_src(t, src)
    defer ir.destroy_module(m)
    testing.expect_value(t, m.structs[0].name, "Shift__m3")
    testing.expect_value(t, m.structs[1].name, "Shift__3")
    testing.expect(t, slice.equal(m.structs[0].mono.args, []string{"-3"}), "the provenance keeps the signed value")
}

@(test)
test_stage12_rejections_with_positions :: proc(t: ^testing.T) {
    Case :: struct {
        src:      string,
        expected: []string,
    }
    HEAD :: "package t\nimport \"raven:spec\"\n"
    BOX :: "Box :: struct($T: typeid) { v: T }\n"
    cases := []Case {
        // where / specialization
        {"package t\nS :: struct($T: typeid) where size_of(T) > 0 { v: T }\nf :: proc() { x: S(u8) }\n", {"E_GENERIC_WHERE 2:31"}},
        {"package t\nf :: proc(x: $T) -> T where size_of(T) > 0 { return x }\ng :: proc(y: u8) -> u8 { return f(y) }\n", {"E_GENERIC_WHERE 2:29"}},
        {"package t\nf :: proc(xs: $T/[]$E) -> u32 { return 0 }\ng :: proc(y: []u8) -> u32 { return f(y) }\n", {"E_GENERIC_SPEC 2:15"}},
        {"package t\nS :: struct($T: typeid/u8) { v: u8 }\nf :: proc() { x: S(u8) }\n", {"E_GENERIC_SPEC 2:17"}},
        // compile-time parameter kinds
        {"package t\nS :: struct($N: bool) { v: u8 }\nf :: proc() { x: S(true) }\n", {"E_GENERIC_SPEC 2:17"}},
        {"package t\nS :: struct($N: int) { v: u8 }\nf :: proc() { x: S(3) }\n", {"E_GENERIC_SPEC 2:17"}},
        {"package t\nS :: struct($N: u32 = 3) { v: u8 }\nf :: proc() { x: S(3) }\n", {"E_GENERIC_SPEC 2:13"}},
        {"package t\nf :: proc($F: proc(u32) -> u32, x: u32) -> u32 { return x }\ng :: proc(x: u32) -> u32 { return x }\nh :: proc() -> u32 { return f(g, 1) }\n", {"E_GENERIC_SPEC 2:15"}},
        // names that would shadow a declaration
        {"package t\nu8x :: struct { v: u8 }\nf :: proc(x: $u8x) -> u8x { return x }\ng :: proc(y: u8) -> u8 { return f(y) }\n", {"E_DUPLICATE_DECL 3:15"}},
        {"package t\nf :: proc(T: u32, x: $T) -> u32 { return T }\ng :: proc(y: u8) -> u32 { return f(1, y) }\n", {"E_DUPLICATE_DECL 2:1"}},
        // uninstantiated
        {"package t\nid_t :: proc(x: $T) -> T { return x }\n", {"E_GENERIC_UNINSTANTIATED 2:1"}},
        {"package t\n" + BOX, {"E_GENERIC_UNINSTANTIATED 2:1"}},
        // arity and shape of the application
        {"package t\n" + BOX + "f :: proc() { x: Box }\n", {"E_GENERIC_SPEC 3:18"}},
        {"package t\n" + BOX + "f :: proc() { x: Box(u8, u8) }\n", {"E_ARITY 3:18"}},
        {"package t\n" + BOX + "f :: proc() { x: Box() }\n", {"E_ARITY 3:18"}},
        {"package t\n" + BOX + "f :: proc() { x: Box(T = u8) }\n", {"E_UNSUPPORTED_SYNTAX 3:22"}},
        {"package t\nS :: struct($N: u8) { d: [N]u8 }\nf :: proc() { x: S(300) }\n", {"E_CONST_RANGE 3:20"}},
        {"package t\nS :: struct($N: u8) { d: [N]u8 }\nf :: proc() { x: S(0) }\n", {"E_ARRAY_LEN 2:27"}},
        {"package t\nS :: struct($N: u8) { d: [N]u8 }\nf :: proc(n: u8) { x: S(n) }\n", {"E_UNKNOWN_IDENT 3:25"}},
        {"package t\n" + BOX + "f :: proc() { x: Box(f) }\n", {"E_UNKNOWN_TYPE 3:22"}},
        {"package t\nnotgeneric :: struct { v: u8 }\nf :: proc() { x: notgeneric(u8) }\n", {"E_UNSUPPORTED_TYPE 3:18"}},
        {"package t\n" + BOX + "f :: proc() { x: Box(f32) }\n", {"E_FLOAT 3:22"}},
        {"package t\n" + BOX + "f :: proc() { x: Box([]u8) }\n", {"E_SLICE_FIELD 3:22"}},
        // inference
        {"package t\nid_t :: proc(x: $T) -> T { return x }\nf :: proc() -> u32 { return id_t(5) }\n", {"E_GENERIC_SPEC 3:29"}},
        {"package t\nid_t :: proc(x: $T) -> T { return x }\nf :: proc(a: u8) -> u8 { return id_t(a, a) }\n", {"E_ARITY 3:33"}},
        {"package t\nmax_t :: proc(a, b: $T) -> T { return a }\nf :: proc(a: u8, b: u16) -> u8 { return max_t(a, b) }\n", {"E_TYPE_MISMATCH 3:50"}},
        {"package t\nmax_t :: proc(a, b: $T) -> T { return a }\nf :: proc(a: u8, b: bool) -> u8 { return max_t(a, b) }\n", {"E_TYPE_MISMATCH 3:51"}},
        {"package t\n" + BOX + "get :: proc(b: Box($T), v: T) -> T { return v }\nf :: proc(b: Box(u8), v: u16) -> u16 { return get(b, v) }\n", {"E_TYPE_MISMATCH 4:54"}},
        {"package t\nfirst :: proc(xs: []$T) -> T { return xs[0] }\nf :: proc(a: u8) -> u8 { return first(a) }\n", {"E_GENERIC_SPEC 3:33"}},
        {"package t\nlen_n :: proc(xs: [$N]$T) -> u32 { return u32(N) }\nf :: proc(a: u8) -> u32 { return len_n(a) }\n", {"E_GENERIC_SPEC 3:34"}},
        {"package t\nf :: proc($T: typeid, x: T) -> T { return x }\ng :: proc(a: u16) -> u8 { return f(u8, a) }\n", {"E_TYPE_MISMATCH 3:40"}},
        {"package t\nf :: proc($T: typeid, x: T) -> T { return x }\ng :: proc(a: u16) -> u16 { return f(a, a) }\n", {"E_UNKNOWN_TYPE 3:37"}},
        {"package t\nf :: proc($N: u8, x: u8) -> u8 { return x + N }\ng :: proc(a: u8) -> u8 { return f(a, a) }\n", {"E_UNKNOWN_IDENT 3:35"}},
        {"package t\nf :: proc($N: u8, x: u8) -> u8 { return x + N }\ng :: proc(a: u8) -> u8 { return f(300, a) }\n", {"E_CONST_RANGE 3:35"}},
        // a generic is not a value, and a state-update generic needs the state
        {"package t\nid_t :: proc(x: $T) -> T { return x }\nf :: proc() { y := id_t }\n", {"E_UNKNOWN_IDENT 3:20", "E_GENERIC_UNINSTANTIATED 2:1"}},
        {"package t\nBox :: struct($T: typeid) { v: T }\nset :: proc(b: ^Box($T), v: T) { b.v = v }\nf :: proc(b: Box(u8)) { set(b, 1) }\n", {"E_STATE_CALL_POSITION 4:25"}},
        // instantiation depth / cycles / collisions
        {"package t\nW :: struct($T: typeid) { inner: W(W(T)) }\nf :: proc() { x: W(u8) }\n", {"E_MONO_CYCLE 2:36"}},
        {"package t\nA :: struct($T: typeid) { b: B(T) }\nB :: struct($T: typeid) { a: A(T) }\nf :: proc() { x: A(u8) }\n", {"E_MONO_CYCLE 3:30"}},
        {"package t\nBox :: struct($T: typeid) { v: T }\ngrow :: proc(x: $T) -> u32 { return grow(Box(T){x}) }\nf :: proc() -> u32 { return grow(u8(1)) }\n", {"E_MONO_CYCLE 3:37"}},
        {"package t\nBox__u8 :: struct { z: u8 }\nBox :: struct($T: typeid) { v: T }\nf :: proc() { x: Box(u8) }\n", {"E_MONO_COLLISION 4:18"}},
        {"package t\nid_t :: proc(x: $T) -> T { return x }\nid_t__u8 :: proc(x: u8) -> u8 { return x }\nf :: proc(a: u8) -> u8 { return id_t(a) }\n", {"E_MONO_COLLISION 4:33"}},
        // the body is checked per instance
        {"package t\nacc :: proc(xs: [2]$T) -> u32 { s: u32 = 0\n    s += xs[0]\n    return s }\nf :: proc(a: [2]u8) -> u32 { return acc(a) }\n", {"E_TYPE_MISMATCH 3:5"}},
        {"package t\nBox :: struct($T: typeid) { v: T, w: u8 }\nf :: proc() -> u32 { b: Box(f32)\n return 0 }\n", {"E_FLOAT 3:29"}},
        // typeid and procedure groups
        {"package t\nf :: proc(x: u8, t: typeid) -> u8 { return x }\n", {"E_UNSUPPORTED_TYPE 2:21"}},
        {"package t\na :: proc(x: u8) -> u8 { return x }\ng :: proc{a}\n", {"E_UNSUPPORTED_SYNTAX 3:6"}},
        // the instance of a polymorphic procedure with loops still needs its measure
        {HEAD + "f :: proc(x: $T, n: u32) -> u32 {\n    k := n\n    for k > 0 {\n        k -= 1\n    }\n    return k\n}\ng :: proc(a: u8) -> u32 { return f(a, 3) }\n", {"E_LOOP_NO_TERMINATION 5:5"}},
    }
    for cs in cases {
        m := ir.load_source("t.odin", cs.src, ADV)
        defer ir.destroy_module(m)
        got := diag_list(m)
        want := slice.clone(cs.expected, context.temp_allocator)
        slice.sort(want)
        testing.expectf(t, slice.equal(got, want), "source %q: diagnostics %v, expected %v", cs.src, got, want)
        for d in m.diags {
            testing.expectf(t, len(d.message) > 10, "diagnostic %v needs a meaningful message, got %q", d.code, d.message)
        }
    }
}

@(test)
test_instantiation_notes_name_the_instance_and_the_call_site :: proc(t: ^testing.T) {
    src := "package t\nacc :: proc(xs: [2]$T) -> u32 {\n    s: u32 = 0\n    s += xs[0]\n    return s\n}\nf :: proc(a: [2]u8) -> u32 {\n    return acc(a)\n}\n"
    m := ir.load_source("t.odin", src, ADV)
    defer ir.destroy_module(m)
    testing.expect_value(t, len(m.diags), 1)
    if len(m.diags) == 1 {
        d := m.diags[0]
        testing.expect_value(t, d.code, ir.Diag_Code.E_TYPE_MISMATCH)
        testing.expectf(t, strings.contains(d.message, "[in instantiation of 'acc(u8)' at t.odin:8:12]"), "message: %s", d.message)
    }
}

@(test)
test_unused_generic_with_errors_reports_the_errors_only :: proc(t: ^testing.T) {
    // an invalid declaration is reported once and is not also called uninstantiated
    src := "package t\nS :: struct($T: typeid) where size_of(T) > 0 { v: T }\n"
    m := ir.load_source("t.odin", src, ADV)
    defer ir.destroy_module(m)
    got := diag_list(m)
    testing.expect(t, slice.equal(got, []string{"E_GENERIC_WHERE 2:31"}), "only the where clause")
}

@(test)
test_generic_modules_do_not_leak_and_fragments_stay_separate :: proc(t: ^testing.T) {
    for _ in 0 ..< 10 {
        for pkg in ([?]string{PKG07, "tests/adv_corpus/stage12/valid/generics"}) {
            m := ir.load_path(strings.concatenate({ROOT, pkg}, context.temp_allocator), ADV)
            testing.expect(t, ir.module_ok(m), "module loads")
            json := ir.module_to_json(m, context.temp_allocator)
            testing.expect(t, len(json) > 100, "json")
            ir.destroy_module(m)
        }
    }
    // the core fragment never sees generics: same code as before for a polymorphic procedure
    core := ir.load_source("t.odin", "package t\nid_t :: proc(x: $T) -> T { return x }\n")
    defer ir.destroy_module(core)
    testing.expect(t, len(core.diags) == 1 && core.diags[0].code == .E_POLYMORPHIC, "core: E_POLYMORPHIC")
    core2 := ir.load_source("t.odin", "package t\nBox :: struct($T: typeid) { v: T }\n")
    defer ir.destroy_module(core2)
    saw := false
    for d in core2.diags {
        saw ||= d.code == .E_POLYMORPHIC
    }
    testing.expect(t, saw, "core: E_POLYMORPHIC for structs")
}
