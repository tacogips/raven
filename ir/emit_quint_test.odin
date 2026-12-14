package ir

// Tests of the Quint backend that need no external tool. The semantic evidence
// (extracted Quint evaluated by real Quint against the IR evaluator, TLC/Apalache,
// native replay, mutants) lives in tests/stage7_extract_quint.py.

import "core:strings"
import "core:testing"

@(private = "file")
extract_text :: proc(t: ^testing.T, name, src: string, opts := Options{}) -> (string, []Diagnostic, bool) {
    m := load_source(name, src, opts)
    defer destroy_module(m)
    if !module_ok(m) {
        for d in m.diags {
            testing.expectf(t, false, "unexpected diagnostic: %s", format_diagnostic(d))
        }
        return "", nil, false
    }
    return extract_quint(m, Quint_Options{source_label = name}, context.temp_allocator)
}

@(test)
test_quint_extraction_is_deterministic_and_checked :: proc(t: ^testing.T) {
    src := `package p
Mode :: enum u8 { A, B }
S :: struct { m: Mode, n: u16 }
bump :: proc(s: ^S, by: u16) -> bool {
    if s.n > 100 { return false }
    s.n += by
    return true
}
`
    a, _, ok := extract_text(t, "p.odin", src)
    testing.expect(t, ok)
    b, _, ok2 := extract_text(t, "p.odin", src)
    testing.expect(t, ok2)
    testing.expect_value(t, a, b)
    testing.expect(t, strings.has_prefix(a, "// raven-ir extract-quint (raven-ir/1 quint)\n"))
    testing.expect(t, strings.contains(a, "// source-file: p.odin sha256="))
    testing.expect(t, strings.contains(a, "type S = { m: Mode, n: int }"))
    testing.expect(t, strings.contains(a, "type Mode = Mode_A | Mode_B"))
    testing.expect(t, strings.contains(a, "pure def bump(state_in: S, by: int): { st: S, ret: bool, fault: bool }"))

    testing.expect_value(t, check_quint_text(a, b), Quint_Check.Ok)

    // hand edit of the body, header untouched
    edited, _ := strings.replace_all(a, "> 100", "> 101", context.temp_allocator)
    testing.expect(t, edited != a)
    testing.expect_value(t, check_quint_text(edited, b), Quint_Check.Edited)

    // an old extraction next to changed source: the body is intact, the source differs
    other, _, ok3 := extract_text(t, "p.odin", strings.concatenate({src, "\nextra :: proc() -> u8 { return 1 }\n"}, context.temp_allocator))
    testing.expect(t, ok3)
    testing.expect_value(t, check_quint_text(a, other), Quint_Check.Stale)

    testing.expect_value(t, check_quint_text("module p {}\n", b), Quint_Check.Malformed)
    testing.expect_value(t, check_quint_text("", b), Quint_Check.Malformed)
}

@(test)
test_quint_names_are_mangled_and_collisions_rejected :: proc(t: ^testing.T) {
    src := `package p
val :: proc(set: u8, wrap_u8: u8) -> u8 { return set + wrap_u8 }
t1 :: proc(f2: u8) -> u8 { return f2 }
`
    text, _, ok := extract_text(t, "p.odin", src)
    testing.expect(t, ok)
    testing.expect(t, strings.contains(text, "pure def u_val(u_set: int, u_wrap_u8: int)") ||
        strings.contains(text, "pure def u_val(p_set: int, p_wrap_u8: int)") ||
        strings.contains(text, "pure def u_val(set: int, p_wrap_u8: int)"), text)
    testing.expect(t, strings.contains(text, "pure def u_t1("), text)

    // `val` is reserved and becomes u_val, which a second procedure already uses
    clash := `package p
val :: proc(a: u8) -> u8 { return a }
u_val :: proc(a: u8) -> u8 { return a }
`
    m := load_source("p.odin", clash)
    defer destroy_module(m)
    testing.expect(t, module_ok(m))
    _, diags, ok2 := extract_quint(m, Quint_Options{source_label = "p.odin"}, context.temp_allocator)
    testing.expect(t, !ok2)
    testing.expect_value(t, len(diags), 1)
    if len(diags) == 1 {
        testing.expect_value(t, diags[0].code, Diag_Code.E_DUPLICATE_DECL)
    }
}

@(test)
test_quint_enum_members_are_scoped_by_type :: proc(t: ^testing.T) {
    src := `package p
A :: enum u8 { None, Some }
B :: enum u8 { None, Many }
pick :: proc(a: A, b: B) -> u8 {
    switch a {
    case .None: return 0
    case .Some: return u8(b)
    }
    return 2
}
`
    text, _, ok := extract_text(t, "p.odin", src)
    testing.expect(t, ok)
    testing.expect(t, strings.contains(text, "type A = A_None | A_Some"), text)
    testing.expect(t, strings.contains(text, "type B = B_None | B_Many"), text)
    testing.expect(t, strings.contains(text, "enum_value_B(b)"), text)
}

@(test)
test_quint_helpers_follow_use :: proc(t: ^testing.T) {
    // no arithmetic: no helper at all
    plain, _, ok := extract_text(t, "p.odin", "package p\nsame :: proc(a: u8, b: u8) -> bool { return a == b }\n")
    testing.expect(t, ok)
    testing.expect(t, !strings.contains(plain, "wrap_"), plain)
    testing.expect(t, !strings.contains(plain, "in_u8"), plain)

    wrapped, _, ok2 := extract_text(t, "p.odin", "package p\nadd :: proc(a: u8, b: u8) -> u8 { return a + b }\n")
    testing.expect(t, ok2)
    testing.expect(t, strings.contains(wrapped, "pure def wrap_u8(x: int): int = wrap_modulo(x, 256)"), wrapped)
    testing.expect(t, !strings.contains(wrapped, "in_u8"), wrapped)

    checked, _, ok3 := extract_text(t, "p.odin", "package p\n@(raven_checked)\nadd :: proc(a: u8, b: u8) -> u8 { return a + b }\n")
    testing.expect(t, ok3)
    testing.expect(t, strings.contains(checked, "pure def in_u8(x: int): bool = x >= 0 and x <= 255"), checked)
    testing.expect(t, strings.contains(checked, "val e3 = not(in_u8(t2))") || strings.contains(checked, "not(in_u8("), checked)
}

@(test)
test_quint_gate_controller_extracts :: proc(t: ^testing.T) {
    m := load_path(ROOT + "examples/gate_controller")
    defer destroy_module(m)
    testing.expect(t, module_ok(m))
    text, diags, ok := extract_quint(m, Quint_Options{source_label = "examples/gate_controller"}, context.temp_allocator)
    testing.expectf(t, ok, "%v", diags)
    testing.expect(t, strings.contains(text, "module gate_controller {"))
    for name in ([]string{"safe_to_open", "headroom", "headroom_checked", "next_arm_ticks", "saturating_incr", "init", "enter_fault", "sense", "step", "update", "margin"}) {
        testing.expectf(t, strings.contains(text, strings.concatenate({"pure def ", name, "("}, context.temp_allocator)), "missing %s", name)
    }
    // a faulting operation never writes the state: every call site tests the callee's fault
    testing.expect(t, strings.contains(text, "if (t3.fault) { ...f2, done: true, fault: true }"), text)
}

@(test)
test_quint_vectors_are_reproducible :: proc(t: ^testing.T) {
    m := load_path(ROOT + "examples/gate_controller")
    defer destroy_module(m)
    a, ok := quint_vectors(m, "gate_controller", 3, 16)
    testing.expect(t, ok)
    b, ok2 := quint_vectors(m, "gate_controller", 3, 16)
    testing.expect(t, ok2)
    testing.expect_value(t, a, b)
    c, ok3 := quint_vectors(m, "gate_controller", 4, 16)
    testing.expect(t, ok3)
    testing.expect(t, a != c)
    testing.expect(t, strings.contains(a, "import gate_controller.* from \"./gate_controller\""))
    testing.expect(t, strings.contains(a, "run vec_step_0"))
    delete(a)
    delete(b)
    delete(c)
}
