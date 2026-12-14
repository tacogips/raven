package ir

// Tests of the frontend, the IR validator and the reference semantics.
//
// Run with: odin test ir -custom-attribute:raven_checked,raven_wrap
// (the gate controller example is compiled natively for the differential test).
//
// Evidence layers:
//   1. every supported construct lowers and validates, JSON is deterministic;
//   2. the IR evaluator agrees with the *native Odin compiler* on every
//      arithmetic/bitwise/shift/division/comparison/cast operator, all eight
//      integer widths, edge values, wrapping and checked modes;
//   3. the gate controller IR agrees with the compiled gate controller on
//      random event/pressure traces, and its invariants hold on those traces;
//   4. the valid corpus lowers, the invalid corpus is rejected with the exact
//      code and file:line:col recorded in each file's `// expect:` header;
//   5. loading and destroying a module leaks nothing.

import gc "../examples/gate_controller"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import "base:intrinsics"

ROOT :: #directory + "../"

// ---------------------------------------------------------------- helpers

load_ok :: proc(t: ^testing.T, name, src: string, opts := Options{}) -> ^Module {
    m := load_source(name, src, opts)
    if !module_ok(m) {
        for d in m.diags {
            testing.expectf(t, false, "unexpected diagnostic: %s", format_diagnostic(d))
        }
    }
    return m
}

diag_strings :: proc(m: ^Module) -> []string {
    out := make([]string, len(m.diags), context.temp_allocator)
    for d, i in m.diags {
        out[i] = fmt.tprintf("%v %d:%d", d.code, d.span.start_line, d.span.start_col)
    }
    return out
}

expect_rejected :: proc(t: ^testing.T, src: string, expected: ..string) {
    m := load_source("t.odin", src)
    defer destroy_module(m)
    got := diag_strings(m)
    testing.expectf(t, slice.equal(got, expected), "diagnostics %v, expected %v", got, expected)
}

run_int :: proc(t: ^testing.T, m: ^Module, name: string, args: ..i128) -> (v: i128, f: Fault) {
    vals := make([]Value, len(args), context.temp_allocator)
    for a, i in args {
        vals[i] = value_int(a)
    }
    ret, fault, ok := call_proc(m, name, nil, vals, context.temp_allocator)
    testing.expectf(t, ok, "call of %s failed", name)
    return ret.i, fault
}

// ---------------------------------------------------------------- 1. constructs

@(test)
test_gate_controller_lowers :: proc(t: ^testing.T) {
    m := load_path(ROOT + "examples/gate_controller")
    defer destroy_module(m)
    for d in m.diags {
        testing.expectf(t, false, "%s", format_diagnostic(d))
    }
    testing.expect_value(t, m.package_name, "gate_controller")
    testing.expect_value(t, len(m.enums), 2)
    testing.expect_value(t, len(m.structs), 1)
    testing.expect_value(t, len(m.consts), 3)
    testing.expect_value(t, len(m.procs), 11)
    testing.expect_value(t, len(validate_module(m)), 0)

    st := find_struct(m, "State")
    testing.expect(t, st != nil && len(st.fields) == 5)
    if st != nil {
        testing.expect_value(t, st.span.start_line, 36)
        testing.expect_value(t, st.fields[2].name, "threshold")
        testing.expect(t, types_equal(st.fields[2].type, type_int(.I32)))
    }
    step := find_proc(m, "step")
    testing.expect(t, step != nil && step.kind == .State_Update && step.has_result && step.mode == .Checked)
    sd := find_proc(m, "safe_to_open")
    testing.expect(t, sd != nil && sd.kind == .Pure && sd.mode == .Wrap)
    testing.expect_value(t, len(find_proc(m, "headroom").callees), 0)
    testing.expect_value(t, len(find_proc(m, "update").callees), 2)

    // three checked operations carry a no_overflow obligation; wrapping `headroom` none
    obs := collect_obligations(m, context.temp_allocator)
    testing.expect_value(t, len(obs), 3)
    for ob in obs {
        testing.expect_value(t, ob.kind, Obligation_Kind.No_Overflow)
        testing.expect(t, ob.proc_name != "headroom")
    }
}

@(test)
test_json_is_deterministic :: proc(t: ^testing.T) {
    a := load_path(ROOT + "examples/gate_controller")
    b := load_path(ROOT + "examples/gate_controller")
    defer destroy_module(a)
    defer destroy_module(b)
    ja := module_to_json(a, context.temp_allocator)
    jb := module_to_json(b, context.temp_allocator)
    testing.expect(t, len(ja) > 1000)
    testing.expect(t, ja == jb)
    testing.expect(t, strings.contains(ja, `"raven-ir/1"`))
    testing.expect(t, strings.contains(ja, `"No_Overflow"`))
    testing.expect(t, strings.contains(ja, `"gate_controller.odin:`))
}

CONSTRUCTS :: `package t

Level :: enum u8 { Low, Mid = 5, High }
Pair :: struct { lo: u8, hi: u8 }
Box :: struct { p: Pair, on: bool, lv: Level }
Small :: u8 // alias
LIMIT :: 300
MASK :: u16(0xFF00)
FLAG :: true
SHIFTED :: 1 << 4

classify :: proc(x: u32) -> Level {
    if x < 10 {
        return .Low
    } else if x < 100 {
        return .Mid
    }
    return Level.High
}

pick :: proc(l: Level, a: i16) -> i16 {
    switch l {
    case .Low: return a
    case .Mid: return -a
    case .High: return a / 2
    }
    return 0
}

code :: proc(n: u8) -> u8 {
    switch n {
    case 0, 1: return 10
    case 2: return 20
    case: return 30
    }
}

mk :: proc(a: u8) -> Box {
    return Box{p = Pair{lo = a, hi = a + 1}, lv = .Mid}
}

lowbits :: proc(b: Box) -> u16 {
    return u16(b.p.lo) | (u16(b.p.hi) << 8) & MASK
}

bump :: proc(b: ^Box, d: u8) -> u8 {
    b.p.lo += d
    b.p.hi = b.p.lo ~ 0xFF
    b.on = b.p.lo > 100 && FLAG
    return b.p.lo
}

twice :: proc(b: ^Box) -> u8 {
    first := bump(b, 3)
    second: u8 = bump(b, first)
    return second
}

reset :: proc(b: ^Box) {
    b^ = Box{}
}

snapshot :: proc(b: ^Box) -> u8 {
    old := b^
    b.p.lo = 99
    return old.p.lo
}

consts :: proc(x: Small) -> u16 {
    return u16(x) + LIMIT + SHIFTED
}
`

@(test)
test_supported_constructs :: proc(t: ^testing.T) {
    m := load_ok(t, "constructs.odin", CONSTRUCTS)
    defer destroy_module(m)
    if !module_ok(m) {
        return
    }
    testing.expect_value(t, len(validate_module(m)), 0)

    lv := find_enum(m, "Level")
    testing.expect(t, lv != nil && len(lv.members) == 3 && lv.members[2].value == 6 && lv.backing == .U8)
    testing.expect(t, find_const(m, "LIMIT").type.kind == .Untyped_Int)
    testing.expect(t, find_const(m, "MASK").type.kind == .Int && find_const(m, "MASK").value == 0xFF00)
    testing.expect_value(t, find_const(m, "SHIFTED").value, 16)
    testing.expect_value(t, find_const(m, "FLAG").type.kind, Type_Kind.Bool)

    // the alias is transparent
    testing.expect(t, types_equal(find_proc(m, "consts").locals[0].type, type_int(.U8)))

    allocator := context.temp_allocator
    // classify / pick / code
    v, _ := run_int(t, m, "classify", 5)
    _ = v
    r, _, _ := call_proc(m, "classify", nil, []Value{value_int(50)}, allocator)
    testing.expect_value(t, r.i, 5)
    r, _, _ = call_proc(m, "classify", nil, []Value{value_int(5000)}, allocator)
    testing.expect_value(t, r.i, 6)
    pv, pf := run_int(t, m, "pick", 6, 101)
    testing.expect_value(t, pf.kind, Fault_Kind.None)
    testing.expect_value(t, pv, 50)
    pv, _ = run_int(t, m, "pick", 5, -32768) // unary minus wraps in the default mode
    testing.expect_value(t, pv, -32768)
    cv, _ := run_int(t, m, "code", 1)
    testing.expect_value(t, cv, 10)
    cv, _ = run_int(t, m, "code", 77)
    testing.expect_value(t, cv, 30)
    cv, _ = run_int(t, m, "consts", 1)
    testing.expect_value(t, cv, 317)

    // struct building: omitted `on` is false, hi wraps, lv set
    box, bf, ok := call_proc(m, "mk", nil, []Value{value_int(255)}, allocator)
    testing.expect(t, ok && bf.kind == .None)
    testing.expect_value(t, box.fields[0].fields[0].i, 255)
    testing.expect_value(t, box.fields[0].fields[1].i, 0)
    testing.expect_value(t, box.fields[1].i, 0)
    testing.expect_value(t, box.fields[2].i, 5)

    // single-state update with a result; compound assignment wraps
    state := box
    ret, f, _ := call_proc(m, "bump", &state, []Value{value_int(2)}, allocator)
    testing.expect_value(t, f.kind, Fault_Kind.None)
    testing.expect_value(t, ret.i, 1) // 255 + 2 wraps to 1
    testing.expect_value(t, state.fields[0].fields[0].i, 1)
    testing.expect_value(t, state.fields[0].fields[1].i, 254)
    testing.expect_value(t, state.fields[1].i, 0)

    // state call chain: first = bump(3) = 4, second = bump(4) = 8
    ret, f, _ = call_proc(m, "twice", &state, nil, allocator)
    testing.expect(t, f.kind == .None && ret.i == 8)
    testing.expect_value(t, state.fields[0].fields[0].i, 8)

    // `old := b^` is a value copy: later writes do not alias it
    ret, f, _ = call_proc(m, "snapshot", &state, nil, allocator)
    testing.expect_value(t, ret.i, 8)
    testing.expect_value(t, state.fields[0].fields[0].i, 99)

    ret, f, _ = call_proc(m, "reset", &state, nil, allocator)
    testing.expect(t, f.kind == .None)
    testing.expect_value(t, state.fields[0].fields[0].i, 0)
    testing.expect_value(t, state.fields[2].i, 0)
}

@(test)
test_fault_leaves_state_untouched :: proc(t: ^testing.T) {
    src := `package t
S :: struct { x: u16, y: u16 }

@(raven_checked)
risky :: proc(s: ^S, d: u16) {
    s.y = 7
    s.x = s.x + d
}
`
    m := load_ok(t, "risky.odin", src)
    defer destroy_module(m)
    state := Value{kind = .Struct, fields = []Value{value_int(65000), value_int(1)}}
    _, f, ok := call_proc(m, "risky", &state, []Value{value_int(1000)}, context.temp_allocator)
    testing.expect(t, ok)
    testing.expect_value(t, f.kind, Fault_Kind.Overflow)
    testing.expect_value(t, f.span.start_line, 7)
    testing.expect_value(t, state.fields[0].i, 65000) // not committed
    testing.expect_value(t, state.fields[1].i, 1)
    _, f, _ = call_proc(m, "risky", &state, []Value{value_int(5)}, context.temp_allocator)
    testing.expect_value(t, f.kind, Fault_Kind.None)
    testing.expect_value(t, state.fields[0].i, 65005)
    testing.expect_value(t, state.fields[1].i, 7)
}

@(test)
test_short_circuit_and_guards :: proc(t: ^testing.T) {
    src := `package t
safe_div :: proc(a, b: u8) -> bool {
    return b != 0 && a / b > 1
}
or_guard :: proc(a, b: u8) -> bool {
    return b == 0 || a % b == 0
}
shl :: proc(a: u8, n: u8) -> u8 {
    return a << n
}
sdiv :: proc(a, b: i8) -> i8 {
    return a / b
}
`
    m := load_ok(t, "g.odin", src)
    defer destroy_module(m)
    v, f := run_int(t, m, "safe_div", 9, 0)
    testing.expect(t, f.kind == .None && v == 0) // right operand not evaluated
    v, f = run_int(t, m, "safe_div", 9, 3)
    testing.expect(t, f.kind == .None && v == 1)
    v, f = run_int(t, m, "or_guard", 9, 0)
    testing.expect(t, f.kind == .None && v == 1)
    _, f = run_int(t, m, "shl", 1, 8)
    testing.expect_value(t, f.kind, Fault_Kind.Shift_Range)
    v, f = run_int(t, m, "shl", 0xFF, 7)
    testing.expect(t, f.kind == .None && v == 0x80)
    _, f = run_int(t, m, "sdiv", -128, -1)
    testing.expect_value(t, f.kind, Fault_Kind.Div_Overflow)
    _, f = run_int(t, m, "sdiv", 5, 0)
    testing.expect_value(t, f.kind, Fault_Kind.Div_By_Zero)
    v, f = run_int(t, m, "sdiv", -7, 2)
    testing.expect(t, f.kind == .None && v == -3) // truncation toward zero

    obs := collect_obligations(m, context.temp_allocator)
    kinds: [Obligation_Kind]int
    for ob in obs {
        kinds[ob.kind] += 1
    }
    testing.expect_value(t, kinds[.Div_Nonzero], 3)
    testing.expect_value(t, kinds[.Div_No_Overflow], 1)
    testing.expect_value(t, kinds[.Shift_In_Range], 1)
}

@(test)
test_default_mode_option :: proc(t: ^testing.T) {
    src := `package t
sub :: proc(a: i32, b: i32) -> i32 {
    return a - b
}
@(raven_wrap)
sub_wrap :: proc(a: i32, b: i32) -> i32 {
    return a - b
}
`
    wrap := load_ok(t, "m.odin", src)
    defer destroy_module(wrap)
    checked := load_ok(t, "m.odin", src, Options{default_mode = .Checked})
    defer destroy_module(checked)
    v, f := run_int(t, wrap, "sub", -2147483648, 1)
    testing.expect(t, f.kind == .None && v == 2147483647)
    _, f = run_int(t, checked, "sub", -2147483648, 1)
    testing.expect_value(t, f.kind, Fault_Kind.Overflow)
    v, f = run_int(t, checked, "sub_wrap", -2147483648, 1)
    testing.expect(t, f.kind == .None && v == 2147483647)
    testing.expect_value(t, len(collect_obligations(checked, context.temp_allocator)), 1)
    testing.expect_value(t, len(collect_obligations(wrap, context.temp_allocator)), 0)
}

@(test)
test_constants :: proc(t: ^testing.T) {
    src := `package t
A :: 1 << 20
B :: A * 3 - 5
C : u16 : 40000
D :: u8(C >> 8)
E :: ~0xF & 0xFF
use :: proc(x: u32) -> u32 {
    return x + B
}
`
    m := load_ok(t, "c.odin", src)
    defer destroy_module(m)
    testing.expect_value(t, find_const(m, "A").value, 1048576)
    testing.expect_value(t, find_const(m, "B").value, 3145723)
    testing.expect_value(t, find_const(m, "D").value, 156)
    testing.expect_value(t, find_const(m, "E").value, 240)
    v, f := run_int(t, m, "use", 1)
    testing.expect(t, f.kind == .None && v == 3145724)

    expect_rejected(t, "package t\nX : u8 : 256\n", "E_CONST_RANGE 2:10")
    expect_rejected(t, "package t\nX :: Y\nY :: X\n", "E_CONST_CYCLE 2:1")
    expect_rejected(t, "package t\nX :: 5 / 0\n", "E_CONST_RANGE 2:6")
}

// ---------------------------------------------------------------- 2. differential arithmetic

edge_values :: proc($T: typeid) -> []T {
    vals := make([dynamic]T, context.temp_allocator)
    append(&vals, 0, 1, 2, 3, 7, max(T), max(T) - 1, min(T), min(T) + 1, max(T) / 2, max(T) / 2 + 1, ~T(0), ~T(0) - 1, 100 % max(T))
    return vals[:]
}

arith_source :: proc(name: string) -> string {
    b := strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&b, "package t\n")
    BIN :: [][2]string{
        {"add", "+"}, {"sub", "-"}, {"mul", "*"}, {"div", "/"}, {"rem", "%"}, {"band", "&"}, {"bor", "|"}, {"bxor", "~"},
        {"bandn", "&~"}, {"shl", "<<"}, {"shr", ">>"},
    }
    for op in BIN {
        fmt.sbprintf(&b, "%s :: proc(a, b: %s) -> %s {{ return a %s b }}\n", op[0], name, name, op[1])
    }
    for op in ([][2]string{{"add", "+"}, {"sub", "-"}, {"mul", "*"}}) {
        fmt.sbprintf(&b, "@(raven_checked)\nc%s :: proc(a, b: %s) -> %s {{ return a %s b }}\n", op[0], name, name, op[1])
    }
    CMP :: [][2]string{{"eq", "=="}, {"ne", "!="}, {"lt", "<"}, {"le", "<="}, {"gt", ">"}, {"ge", ">="}}
    for op in CMP {
        fmt.sbprintf(&b, "%s :: proc(a, b: %s) -> bool {{ return a %s b }}\n", op[0], name, op[1])
    }
    fmt.sbprintf(&b, "neg :: proc(a: %s) -> %s {{ return -a }}\n", name, name)
    fmt.sbprintf(&b, "@(raven_checked)\ncneg :: proc(a: %s) -> %s {{ return -a }}\n", name, name)
    fmt.sbprintf(&b, "bnot :: proc(a: %s) -> %s {{ return ~a }}\n", name, name)
    fmt.sbprintf(&b, "mn :: proc(a, b: %s) -> %s {{ return min(a, b) }}\n", name, name)
    fmt.sbprintf(&b, "mx :: proc(a, b: %s) -> %s {{ return max(a, b) }}\n", name, name)
    fmt.sbprintf(&b, "cl :: proc(x, lo, hi: %s) -> %s {{ return clamp(x, lo, hi) }}\n", name, name)
    return strings.to_string(b)
}

@(private = "file")
expect_value_or_fault :: proc(t: ^testing.T, m: ^Module, what: string, name: string, args: []i128, want: i128, want_fault: Fault_Kind) {
    v, f := run_int(t, m, name, ..args)
    if f.kind != want_fault {
        testing.expectf(t, false, "%s %s%v: fault %v, expected %v", what, name, args, f.kind, want_fault)
    } else if want_fault == .None && v != want {
        testing.expectf(t, false, "%s %s%v = %v, native %v", what, name, args, v, want)
    }
}

check_type :: proc(t: ^testing.T, $T: typeid, name: string) {
    src := arith_source(name)
    m := load_ok(t, "arith.odin", src)
    defer destroy_module(m)
    if !module_ok(m) {
        return
    }
    bits := i128(8 * size_of(T))
    signed := min(T) != 0
    vals := edge_values(T)
    for a in vals {
        A := i128(a)
        expect_value_or_fault(t, m, name, "bnot", {A}, i128(~a), .None)
        expect_value_or_fault(t, m, name, "neg", {A}, i128(-a), .None)
        {
            // checked negation faults exactly when the mathematical result leaves the range
            want := Fault_Kind.None
            if (signed && a == min(T)) || (!signed && a != 0) {
                want = .Overflow
            }
            expect_value_or_fault(t, m, name, "cneg", {A}, i128(-a), want)
        }
        for b in vals {
            B := i128(b)
            ab := []i128{A, B}
            expect_value_or_fault(t, m, name, "add", ab, i128(a + b), .None)
            expect_value_or_fault(t, m, name, "sub", ab, i128(a - b), .None)
            expect_value_or_fault(t, m, name, "mul", ab, i128(a * b), .None)
            expect_value_or_fault(t, m, name, "band", ab, i128(a & b), .None)
            expect_value_or_fault(t, m, name, "bor", ab, i128(a | b), .None)
            expect_value_or_fault(t, m, name, "bxor", ab, i128(a ~ b), .None)
            expect_value_or_fault(t, m, name, "bandn", ab, i128(a &~ b), .None)
            r, ov := intrinsics.overflow_add(a, b)
            _ = r
            expect_value_or_fault(t, m, name, "cadd", ab, i128(a + b), .Overflow if ov else .None)
            r, ov = intrinsics.overflow_sub(a, b)
            expect_value_or_fault(t, m, name, "csub", ab, i128(a - b), .Overflow if ov else .None)
            r, ov = intrinsics.overflow_mul(a, b)
            expect_value_or_fault(t, m, name, "cmul", ab, i128(a * b), .Overflow if ov else .None)

            if b == 0 {
                expect_value_or_fault(t, m, name, "div", ab, 0, .Div_By_Zero)
                expect_value_or_fault(t, m, name, "rem", ab, 0, .Div_By_Zero)
            } else if signed && a == min(T) && b == ~T(0) {
                expect_value_or_fault(t, m, name, "div", ab, 0, .Div_Overflow)
                expect_value_or_fault(t, m, name, "rem", ab, 0, .Div_Overflow)
            } else {
                expect_value_or_fault(t, m, name, "div", ab, i128(a / b), .None)
                expect_value_or_fault(t, m, name, "rem", ab, i128(a % b), .None)
            }
            if B < 0 || B >= bits {
                expect_value_or_fault(t, m, name, "shl", ab, 0, .Shift_Range)
                expect_value_or_fault(t, m, name, "shr", ab, 0, .Shift_Range)
            } else {
                expect_value_or_fault(t, m, name, "shl", ab, i128(a << u32(b)), .None)
                expect_value_or_fault(t, m, name, "shr", ab, i128(a >> u32(b)), .None)
            }
            expect_value_or_fault(t, m, name, "eq", ab, i128(a == b), .None)
            expect_value_or_fault(t, m, name, "ne", ab, i128(a != b), .None)
            expect_value_or_fault(t, m, name, "lt", ab, i128(a < b), .None)
            expect_value_or_fault(t, m, name, "le", ab, i128(a <= b), .None)
            expect_value_or_fault(t, m, name, "gt", ab, i128(a > b), .None)
            expect_value_or_fault(t, m, name, "ge", ab, i128(a >= b), .None)
            expect_value_or_fault(t, m, name, "mn", ab, i128(min(a, b)), .None)
            expect_value_or_fault(t, m, name, "mx", ab, i128(max(a, b)), .None)
            for c in vals {
                expect_value_or_fault(t, m, name, "cl", {A, B, i128(c)}, i128(clamp(a, b, c)), .None)
            }
        }
    }
}

@(test)
test_arithmetic_matches_native_i8 :: proc(t: ^testing.T) { check_type(t, i8, "i8") }
@(test)
test_arithmetic_matches_native_i16 :: proc(t: ^testing.T) { check_type(t, i16, "i16") }
@(test)
test_arithmetic_matches_native_i32 :: proc(t: ^testing.T) { check_type(t, i32, "i32") }
@(test)
test_arithmetic_matches_native_i64 :: proc(t: ^testing.T) { check_type(t, i64, "i64") }
@(test)
test_arithmetic_matches_native_u8 :: proc(t: ^testing.T) { check_type(t, u8, "u8") }
@(test)
test_arithmetic_matches_native_u16 :: proc(t: ^testing.T) { check_type(t, u16, "u16") }
@(test)
test_arithmetic_matches_native_u32 :: proc(t: ^testing.T) { check_type(t, u32, "u32") }
@(test)
test_arithmetic_matches_native_u64 :: proc(t: ^testing.T) { check_type(t, u64, "u64") }

check_cast :: proc(t: ^testing.T, $F: typeid, $To: typeid, from, to: string) {
    src := fmt.tprintf("package t\nconv :: proc(a: %s) -> %s {{ return %s(a) }}\n", from, to, to)
    m := load_ok(t, "cast.odin", src)
    defer destroy_module(m)
    if !module_ok(m) {
        return
    }
    for a in edge_values(F) {
        v, f := run_int(t, m, "conv", i128(a))
        want := i128(To(a))
        if f.kind != .None || v != want {
            testing.expectf(t, false, "%s(%s %v) = %v (fault %v), native %v", to, from, a, v, f.kind, want)
        }
    }
}

check_cast_from :: proc(t: ^testing.T, $F: typeid, from: string) {
    check_cast(t, F, i8, from, "i8")
    check_cast(t, F, i16, from, "i16")
    check_cast(t, F, i32, from, "i32")
    check_cast(t, F, i64, from, "i64")
    check_cast(t, F, u8, from, "u8")
    check_cast(t, F, u16, from, "u16")
    check_cast(t, F, u32, from, "u32")
    check_cast(t, F, u64, from, "u64")
}

@(test)
test_conversions_match_native :: proc(t: ^testing.T) {
    check_cast_from(t, i8, "i8")
    check_cast_from(t, i16, "i16")
    check_cast_from(t, i32, "i32")
    check_cast_from(t, i64, "i64")
    check_cast_from(t, u8, "u8")
    check_cast_from(t, u16, "u16")
    check_cast_from(t, u32, "u32")
    check_cast_from(t, u64, "u64")
}

// ---------------------------------------------------------------- 3. gate controller vs native

Rng :: struct {
    s: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
    r.s ~= r.s << 13
    r.s ~= r.s >> 7
    r.s ~= r.s << 17
    return r.s
}

to_value :: proc(s: gc.State) -> Value {
    fields := make([]Value, 5, context.temp_allocator)
    fields[0] = value_enum(i128(s.mode))
    fields[1] = value_int(i128(s.pressure))
    fields[2] = value_int(i128(s.threshold))
    fields[3] = value_int(i128(s.arm_ticks))
    fields[4] = value_int(i128(s.faults))
    return Value{kind = .Struct, fields = fields}
}

states_agree :: proc(v: Value, s: gc.State) -> bool {
    return values_equal(v, to_value(s))
}

THRESHOLDS := [?]i32{min(i32), min(i32) + 65535, -1, 0, 1, 999, 1000, 64999, 65000, 65001, 70000, max(i32)}
PRESSURES := [?]u16{0, 1, 999, 1000, 1001, 64999, 65000, 65001, 65535}

@(test)
test_gate_controller_matches_native :: proc(t: ^testing.T) {
    m := load_path(ROOT + "examples/gate_controller")
    defer destroy_module(m)
    if !module_ok(m) {
        testing.expect(t, false, "gate controller rejected")
        return
    }
    rng := Rng{0x9E3779B97F4A7C15}
    visited: [gc.Mode]int
    accepted, rejected, reset_from_fault: int
    max_faults: u32
    steps_total: int

    for run in 0 ..< 3000 {
        threshold := THRESHOLDS[rng_next(&rng) % len(THRESHOLDS)]
        native: gc.State
        gc.init(&native, threshold)
        ir_state := to_value(gc.State{})
        // init through the IR as well
        _, f, ok := call_proc(m, "init", &ir_state, []Value{value_int(i128(threshold))}, context.temp_allocator)
        if !ok || f.kind != .None || !states_agree(ir_state, native) {
            testing.expectf(t, false, "run %d: init(%v) disagrees", run, threshold)
            return
        }
        if run % 100 == 7 {
            // start close to the saturation point of the fault counter
            native.faults = max(u32) - 2
            ir_state = to_value(native)
        }
        for step in 0 ..< 40 {
            ev := gc.Event(rng_next(&rng) % 4)
            pressure: u16
            if rng_next(&rng) % 3 == 0 {
                pressure = u16(rng_next(&rng))
            } else {
                pressure = PRESSURES[rng_next(&rng) % len(PRESSURES)]
            }
            before := native
            native_ok := gc.update(&native, ev, pressure)
            ret, fault, ran := call_proc(m, "update", &ir_state, []Value{value_enum(i128(ev)), value_int(i128(pressure))}, context.temp_allocator)
            if !ran || fault.kind != .None {
                testing.expectf(t, false, "run %d step %d: IR faulted: %v", run, step, fault)
                return
            }
            if (ret.i != 0) != native_ok || !states_agree(ir_state, native) {
                testing.expectf(t, false, "run %d step %d: update(%v, %v, %v) on %v: native %v -> %v; IR %v -> %v",
                    run, step, before, ev, pressure, before, native_ok, native, ret.i, ir_state)
                return
            }
            // invariants of the example, checked on every visited state
            if native.mode == .Open && i32(native.pressure) > native.threshold {
                testing.expectf(t, false, "run %d step %d: Open above threshold: %v", run, step, native)
                return
            }
            if before.mode == .Fault && ev != .Reset && native.mode != .Fault {
                testing.expectf(t, false, "run %d step %d: Fault was not latching: %v -> %v", run, step, before, native)
                return
            }
            if before.mode == .Fault && ev == .Reset && native.mode == .Closed && native_ok {
                reset_from_fault += 1
            }
            if native.faults < before.faults {
                testing.expectf(t, false, "fault counter went down: %v -> %v", before, native)
                return
            }
            visited[native.mode] += 1
            max_faults = max(max_faults, native.faults)
            if native_ok { accepted += 1 } else { rejected += 1 }
            steps_total += 1
        }
        // margin: the mathematical difference when it fits in i32, a fault otherwise
        mv, mf, _ := call_proc(m, "margin", &ir_state, nil, context.temp_allocator)
        diff := i128(native.threshold) - i128(native.pressure)
        if in_range(.I32, diff) {
            testing.expectf(t, mf.kind == .None && mv.i == diff && gc.headroom(native.pressure, native.threshold) == i32(diff),
                "margin %v: IR %v fault %v", native, mv.i, mf.kind)
        } else {
            testing.expectf(t, mf.kind == .Overflow, "margin %v should overflow", native)
        }
    }
    // the random walk must actually exercise the machine
    testing.expectf(t, visited[.Closed] > 1000 && visited[.Arming] > 1000 && visited[.Open] > 100 && visited[.Fault] > 1000,
        "coverage too low: %v", visited)
    testing.expect(t, accepted > 1000 && rejected > 1000 && reset_from_fault > 100)
    testing.expect_value(t, max_faults, max(u32)) // the saturation point was reached
    testing.expect_value(t, steps_total, 3000 * 40)
}

@(test)
test_gate_controller_checked_domain :: proc(t: ^testing.T) {
    m := load_path(ROOT + "examples/gate_controller")
    defer destroy_module(m)
    // next_arm_ticks is only specified for ticks <= ARM_TICKS; outside, the checked add faults
    v, f := run_int(t, m, "next_arm_ticks", 2)
    testing.expect(t, f.kind == .None && v == 3)
    v, f = run_int(t, m, "next_arm_ticks", 200)
    testing.expect(t, f.kind == .None && v == 3)
    _, f = run_int(t, m, "next_arm_ticks", 255)
    testing.expect_value(t, f.kind, Fault_Kind.Overflow)
    // the wrapping variant is specified to wrap
    v, f = run_int(t, m, "headroom", 1, -2147483648)
    testing.expect(t, f.kind == .None && v == i128(gc.headroom(1, min(i32))))
    _, f = run_int(t, m, "headroom_checked", 1, -2147483648)
    testing.expect_value(t, f.kind, Fault_Kind.Overflow)
    v, f = run_int(t, m, "saturating_incr", 4294967295)
    testing.expect(t, f.kind == .None && v == 4294967295)
}

// ---------------------------------------------------------------- 4. corpus

Expectation :: struct {
    code: string,
    line: int,
    col:  int,
}

read_text :: proc(path: string) -> (string, bool) {
    data, err := os.read_entire_file_from_path(path, context.temp_allocator)
    return string(data), err == nil
}

parse_expectations :: proc(src: string) -> (out: [dynamic]string, odin_invalid: bool) {
    out = make([dynamic]string, context.temp_allocator)
    it := src
    for line in strings.split_lines_iterator(&it) {
        if strings.has_prefix(line, "// expect: ") {
            append(&out, strings.trim_space(line[len("// expect: "):]))
        } else if strings.has_prefix(line, "// odin-check: fails") {
            odin_invalid = true
        }
    }
    slice.sort(out[:])
    return
}

@(test)
test_valid_corpus :: proc(t: ^testing.T) {
    dir := ROOT + "tests/ir_corpus/valid"
    infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
    testing.expectf(t, err == nil, "cannot read %s", dir)
    count := 0
    for info in infos {
        path := fmt.tprintf("%s/%s", dir, info.name)
        if info.type != .Directory && !strings.has_suffix(info.name, ".odin") {
            continue
        }
        m := load_path(path)
        for d in m.diags {
            testing.expectf(t, false, "%s: %s", info.name, format_diagnostic(d))
        }
        testing.expectf(t, len(validate_module(m)) == 0, "%s: IR validation failed", info.name)
        testing.expectf(t, len(m.procs) > 0, "%s: no procedures", info.name)
        j1 := module_to_json(m, context.temp_allocator)
        m2 := load_path(path)
        j2 := module_to_json(m2, context.temp_allocator)
        testing.expectf(t, j1 == j2, "%s: JSON is not deterministic", info.name)
        destroy_module(m)
        destroy_module(m2)
        count += 1
    }
    testing.expectf(t, count >= 8, "valid corpus has only %d entries", count)
}

@(test)
test_invalid_corpus :: proc(t: ^testing.T) {
    dir := ROOT + "tests/ir_corpus/invalid"
    infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
    testing.expectf(t, err == nil, "cannot read %s", dir)
    count, diagnostics := 0, 0
    for info in infos {
        if !strings.has_suffix(info.name, ".odin") {
            continue
        }
        path := fmt.tprintf("%s/%s", dir, info.name)
        src, ok := read_text(path)
        testing.expectf(t, ok, "cannot read %s", path)
        want, _ := parse_expectations(src)
        testing.expectf(t, len(want) > 0, "%s: no `// expect:` header", info.name)
        m := load_path(path)
        got := make([dynamic]string, context.temp_allocator)
        for d in m.diags {
            testing.expectf(t, d.span.file == info.name, "%s: diagnostic in file %s", info.name, d.span.file)
            append(&got, fmt.tprintf("%v %d:%d", d.code, d.span.start_line, d.span.start_col))
        }
        slice.sort(got[:])
        testing.expectf(t, slice.equal(got[:], want[:]), "%s: got %v, expected %v", info.name, got[:], want[:])
        diagnostics += len(got)
        destroy_module(m)
        count += 1
    }
    testing.expectf(t, count >= 20, "invalid corpus has only %d files", count)
    testing.expectf(t, diagnostics >= 40, "invalid corpus has only %d diagnostics", diagnostics)
}

// ---------------------------------------------------------------- inline rejections

@(test)
test_rejections_have_exact_positions :: proc(t: ^testing.T) {
    expect_rejected(t, "package t\nf :: proc() -> u32 {\n    x := 5\n    return u32(x)\n}\n", "E_INFERRED_INT 3:10")
    expect_rejected(t, "package t\nf :: proc(a: int) -> u8 {\n    return 0\n}\n", "E_PLATFORM_INT 2:14")
    expect_rejected(t, "package t\ncounter: u32\n", "E_GLOBAL_VAR 2:1")
    expect_rejected(t, "package t\nimport \"core:fmt\"\n", "E_IMPORT 2:1")
    expect_rejected(t, "package t\nS :: struct { a: f32 }\n", "E_FLOAT 2:18")
    expect_rejected(t, "package t\nM :: enum { A, B }\n", "E_ENUM_BACKING 2:6")
    expect_rejected(t, "package t\nU :: union { u8, u16 }\n", "E_UNION 2:6")
    expect_rejected(t, "package t\nf :: proc(x: u8) -> u8 {\n    for i in 0..<3 {\n    }\n    return x\n}\n", "E_LOOP 3:5")
    expect_rejected(t, "package t\nf :: proc(x: u8) -> u8 {\n    return x +\n}\n", "E_PARSE 4:1")
}

// ---------------------------------------------------------------- 5. lifetimes

@(test)
test_no_leaks_on_success_and_rejection :: proc(t: ^testing.T) {
    sources := [?]string{CONSTRUCTS, "package t\nf :: proc(a: int) -> int { return a }\n", "package t\nx := 1\nf :: proc( {"}
    for src in sources {
        track: mem.Tracking_Allocator
        mem.tracking_allocator_init(&track, context.allocator)
        alloc := mem.tracking_allocator(&track)
        m := load_source("leak.odin", src, Options{}, alloc)
        j := module_to_json(m, alloc)
        delete(j, alloc)
        destroy_module(m)
        testing.expectf(t, len(track.allocation_map) == 0, "%d leaked allocations", len(track.allocation_map))
        testing.expectf(t, len(track.bad_free_array) == 0, "%d bad frees", len(track.bad_free_array))
        mem.tracking_allocator_destroy(&track)
    }
    free_all(context.temp_allocator)
}
