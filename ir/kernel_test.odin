package ir

// Tests of the production kernel wiring (ir/kernel via kernel_bridge.odin) and of the
// emit_lean.odin fixes. The universal statements about the kernel are proved in Lean
// (proofs/self/IrKernelProofs.lean); these are the executable counterparts:
//   * enum order agreement between ir and ir/kernel (the bridge casts),
//   * an independent i128 reference of the pre-kernel evaluator rules, compared with the
//     kernel on boundary operands for every width, mode and operation,
//   * regressions for the name-freshness / exhaustive-switch bugs.

import kernel "kernel"
import "core:strings"
import "core:testing"

@(test)
test_kernel_enums_agree_with_ir :: proc(t: ^testing.T) {
    testing.expect_value(t, int(Int_Kind.I8), int(kernel.Int_Kind.I8))
    testing.expect_value(t, int(Int_Kind.I64), int(kernel.Int_Kind.I64))
    testing.expect_value(t, int(Int_Kind.U8), int(kernel.Int_Kind.U8))
    testing.expect_value(t, int(Int_Kind.U64), int(kernel.Int_Kind.U64))
    testing.expect_value(t, int(Overflow_Mode.Wrap), int(kernel.Overflow_Mode.Wrap))
    testing.expect_value(t, int(Overflow_Mode.Checked), int(kernel.Overflow_Mode.Checked))
    testing.expect_value(t, int(Fault_Kind.None), int(kernel.Fault_Kind.None))
    testing.expect_value(t, int(Fault_Kind.Div_By_Zero), int(kernel.Fault_Kind.Div_By_Zero))
    testing.expect_value(t, int(Fault_Kind.Div_Overflow), int(kernel.Fault_Kind.Div_Overflow))
    testing.expect_value(t, int(Fault_Kind.Shift_Range), int(kernel.Fault_Kind.Shift_Range))
    testing.expect_value(t, int(Fault_Kind.Overflow), int(kernel.Fault_Kind.Overflow))
    testing.expect_value(t, len(Int_Kind), 8)
}

// ------------------------------------------------------------ i128 reference rules

@(private = "file")
ref_bits :: proc(k: Int_Kind) -> u32 {
    switch k {
    case .I8, .U8:   return 8
    case .I16, .U16: return 16
    case .I32, .U32: return 32
    case .I64, .U64: return 64
    }
    return 0
}

@(private = "file")
ref_signed :: proc(k: Int_Kind) -> bool {
    return k == .I8 || k == .I16 || k == .I32 || k == .I64
}

@(private = "file")
ref_min :: proc(k: Int_Kind) -> i128 {
    return -(i128(1) << (ref_bits(k) - 1)) if ref_signed(k) else 0
}

@(private = "file")
ref_max :: proc(k: Int_Kind) -> i128 {
    return (i128(1) << (ref_bits(k) - 1)) - 1 if ref_signed(k) else (i128(1) << ref_bits(k)) - 1
}

@(private = "file")
ref_wrap :: proc(k: Int_Kind, v: i128) -> i128 {
    bits := ref_bits(k)
    r := v & ((i128(1) << bits) - 1)
    if ref_signed(k) && r >= (i128(1) << (bits - 1)) {
        r -= i128(1) << bits
    }
    return r
}

@(private = "file")
Ref :: struct {
    v: i128,
    f: Fault_Kind,
}

@(private = "file")
ref_arith :: proc(op: Binary_Op, k: Int_Kind, mode: Overflow_Mode, a, b: i128) -> Ref {
    res: i128
    #partial switch op {
    case .Add: res = a + b
    case .Sub: res = a - b
    case .Mul: res = a * b // |a|, |b| < 2^64: exact in i128
    }
    if mode == .Checked {
        if res < ref_min(k) || res > ref_max(k) {
            return Ref{0, .Overflow}
        }
        return Ref{res, .None}
    }
    return Ref{ref_wrap(k, res), .None}
}

@(private = "file")
ref_divrem :: proc(op: Binary_Op, k: Int_Kind, a, b: i128) -> Ref {
    if b == 0 {
        return Ref{0, .Div_By_Zero}
    }
    if ref_signed(k) && a == ref_min(k) && b == -1 {
        return Ref{0, .Div_Overflow}
    }
    return Ref{a / b, .None} if op == .Div else Ref{a % b, .None}
}

@(private = "file")
ref_shift :: proc(op: Binary_Op, k: Int_Kind, a, c: i128) -> Ref {
    if c < 0 || c >= i128(ref_bits(k)) {
        return Ref{0, .Shift_Range}
    }
    if op == .Shl {
        return Ref{ref_wrap(k, a << u32(c)), .None}
    }
    return Ref{a >> u32(c), .None}
}

@(private = "file")
operands :: proc(k: Int_Kind) -> [dynamic]i128 {
    out := make([dynamic]i128, context.temp_allocator)
    lo, hi := ref_min(k), ref_max(k)
    for v in ([?]i128{lo, lo + 1, lo + 2, -128, -3, -2, -1, 0, 1, 2, 3, 7, 100, 127, 128, 255, 256, 32767, 32768, 65535, 65536,
                      2147483647, 2147483648, 4294967295, 4294967296, hi - 2, hi - 1, hi}) {
        if v >= lo && v <= hi {
            append(&out, v)
        }
    }
    return out
}

@(test)
test_kernel_bounds_and_wrap_match_reference :: proc(t: ^testing.T) {
    for k in Int_Kind {
        testing.expect_value(t, int_bits(k), int(ref_bits(k)))
        testing.expect_value(t, int_signed(k), ref_signed(k))
        testing.expect_value(t, int_min(k), ref_min(k))
        testing.expect_value(t, int_max(k), ref_max(k))
        probes := [?]i128{-(i128(1) << 70), -(i128(1) << 64) - 1, -(i128(1) << 63), -(i128(1) << 63) - 1, -300, -129, -128, -1, 0, 1, 127, 128,
                          255, 256, 1 << 31, 1 << 32, (1 << 63) - 1, 1 << 63, 1 << 64, (1 << 64) + 5, (1 << 70) + 3}
        for v in probes {
            testing.expectf(t, wrap_to(k, v) == ref_wrap(k, v), "wrap_to(%v, %v) = %v, want %v", k, v, wrap_to(k, v), ref_wrap(k, v))
        }
    }
}

@(test)
test_kernel_arithmetic_matches_reference :: proc(t: ^testing.T) {
    for k in Int_Kind {
        ops := operands(k)
        for a in ops {
            for b in ops {
                for mode in Overflow_Mode {
                    for op in ([?]Binary_Op{.Add, .Sub, .Mul}) {
                        got := kernel_arith(op, k, mode, a, b)
                        want := ref_arith(op, k, mode, a, b)
                        testing.expectf(t, got.value == want.v && got.fault == want.f, "%v %v %v %v %v: got %v, want %v", op, k, mode, a, b, got, want)
                    }
                }
                for op in ([?]Binary_Op{.Div, .Rem}) {
                    got := kernel_divrem(op, k, a, b)
                    want := ref_divrem(op, k, a, b)
                    testing.expectf(t, got.value == want.v && got.fault == want.f, "%v %v %v %v: got %v, want %v", op, k, a, b, got, want)
                }
            }
            // neg is 0 - a
            for mode in Overflow_Mode {
                got := kernel_neg(k, mode, a)
                want := ref_arith(.Sub, k, mode, 0, a)
                testing.expectf(t, got.value == want.v && got.fault == want.f, "neg %v %v %v", k, mode, a)
            }
            for c in ([?]i128{-(i128(1) << 80), -2, -1, 0, 1, 7, 8, 15, 16, 31, 32, 33, 63, 64, 65, 1 << 40, 1 << 80}) {
                for op in ([?]Binary_Op{.Shl, .Shr}) {
                    got := kernel_shift(op, k, a, c)
                    want := ref_shift(op, k, a, c)
                    testing.expectf(t, got.value == want.v && got.fault == want.f, "%v %v %v %v: got %v, want %v", op, k, a, c, got, want)
                }
            }
        }
    }
}

@(test)
test_kernel_guard_elision_matches_rule :: proc(t: ^testing.T) {
    for k in Int_Kind {
        for lit in ([?]i128{-1, 0, 1, 2, 7, 8, 31, 32, 63, 64, 65}) {
            if lit < ref_min(k) || lit > ref_max(k) {
                continue
            }
            want_div := lit != 0 && (!ref_signed(k) || lit != -1)
            testing.expectf(t, kernel_can_elide_div(k, true, lit) == want_div, "div %v %v", k, lit)
            testing.expectf(t, !kernel_can_elide_div(k, false, lit), "non-literal divisor must keep its guard")
            want_shift := lit >= 0 && lit < i128(ref_bits(k))
            testing.expectf(t, kernel_can_elide_shift(k, true, lit) == want_shift, "shift %v %v", k, lit)
            testing.expectf(t, !kernel_can_elide_shift(k, false, lit), "non-literal shift must keep its guard")
        }
    }
}

@(test)
test_kernel_commit_decision :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator // the evaluator allocates its frames and results
    testing.expect(t, tx_decide(.None).commit)
    for f in Fault_Kind {
        if f == .None {continue}
        testing.expect(t, !tx_decide(f).commit)
    }
    // the state-update call of the evaluator rolls back on a fault and commits otherwise
    m := load_source("tx.odin", `package p
S :: struct { n: u8 }
bump :: proc(s: ^S, d: u8) -> u8 {
    s.n = 5
    return 10 / d
}
`)
    defer destroy_module(m)
    testing.expect(t, module_ok(m))
    s := value_struct([]Value{value_int(1)})
    _, f, ok := call_proc(m, "bump", &s, []Value{value_int(0)})
    testing.expect(t, ok)
    testing.expect_value(t, f.kind, Fault_Kind.Div_By_Zero)
    testing.expect_value(t, s.fields[0].i, 1) // rolled back
    _, f2, ok2 := call_proc(m, "bump", &s, []Value{value_int(2)})
    testing.expect(t, ok2)
    testing.expect_value(t, f2.kind, Fault_Kind.None)
    testing.expect_value(t, s.fields[0].i, 5) // committed
}

// ------------------------------------------------------------ emit_lean.odin fixes

@(private = "file")
lean_of :: proc(t: ^testing.T, src: string) -> string {
    m := load_source("p.odin", src)
    defer destroy_module(m)
    if !module_ok(m) {
        for d in m.diags {
            testing.expectf(t, false, "unexpected diagnostic: %s", format_diagnostic(d))
        }
        return ""
    }
    text, _, ok := extract_lean(m, Lean_Options{source_label = "p.odin"}, context.temp_allocator)
    testing.expect(t, ok)
    return text
}

@(test)
test_lean_shadowed_local_does_not_capture_suffix_parameter :: proc(t: ^testing.T) {
    text := lean_of(t, `package p
f :: proc(x: u8, x_2: u8) -> u8 {
    {
        x: u8 = 1
        return x + x_2
    }
}
`)
    testing.expect(t, strings.contains(text, "(x : UInt8) (x_2 : UInt8)"), text)
    testing.expect(t, strings.contains(text, "let mut x_3 : UInt8 := (1 : UInt8)"), text)
    testing.expect(t, strings.contains(text, "(x_3 + x_2)"), text)
}

@(test)
test_lean_state_parameter_does_not_hide_type_name :: proc(t: ^testing.T) {
    text := lean_of(t, `package p
Mode :: enum u8 { A, B }
S :: struct { m: Mode }
step :: proc(Mode: ^S) {
    Mode.m = .B
}
`)
    testing.expect(t, strings.contains(text, "(Mode_state : S)"), text)
    testing.expect(t, strings.contains(text, "Mode.B"), text)
    testing.expect(t, !strings.contains(text, "(Mode : S)"), text)
}

@(test)
test_lean_exhaustive_enum_switch_with_dead_default_has_no_dead_tail :: proc(t: ^testing.T) {
    text := lean_of(t, `package p
Mode :: enum u8 { A, B }
f :: proc(m: Mode) -> u8 {
    r: u8 = 0
    switch m {
    case .A:
        return 1
    case .B:
        return 2
    case:
        r = 3
    }
    return r + 9
}
`)
    // every emitted arm returns, so the trailing `return 9` is unreachable and not emitted
    testing.expect(t, !strings.contains(text, "(9 : UInt8)"), text)
    testing.expect(t, !strings.contains(text, "| _ =>"), text)
}
