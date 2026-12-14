package ir

// Tests of the Lean backend that need no external tool. The semantic evidence (the
// extracted Lean evaluated by real Lean against the IR evaluator, the universal
// proofs, mutants that break them) lives in tests/stage8_extract_lean.py.

import "core:strings"
import "core:testing"

@(private = "file")
lean_text :: proc(t: ^testing.T, name, src: string, opts := Options{}) -> (string, []Diagnostic, bool) {
    m := load_source(name, src, opts)
    defer destroy_module(m)
    if !module_ok(m) {
        for d in m.diags {
            testing.expectf(t, false, "unexpected diagnostic: %s", format_diagnostic(d))
        }
        return "", nil, false
    }
    return extract_lean(m, Lean_Options{source_label = name}, context.temp_allocator)
}

@(test)
test_lean_extraction_is_deterministic_and_checked :: proc(t: ^testing.T) {
    src := `package p
Mode :: enum u8 { A, B }
S :: struct { m: Mode, n: u16 }
bump :: proc(s: ^S, by: u16) -> bool {
    if s.n > 100 { return false }
    s.n += by
    return true
}
`
    a, _, ok := lean_text(t, "p.odin", src)
    testing.expect(t, ok)
    b, _, ok2 := lean_text(t, "p.odin", src)
    testing.expect(t, ok2)
    testing.expect_value(t, a, b)
    testing.expect(t, strings.has_prefix(a, "-- raven-ir extract-lean (raven-ir/1 lean)\n"))
    testing.expect(t, strings.contains(a, "-- source-file: p.odin sha256="))
    testing.expect(t, strings.contains(a, "namespace P\n"), a)
    testing.expect(t, strings.contains(a, "inductive Mode where\n  | A\n  | B\n  deriving Repr, DecidableEq, Inhabited"), a)
    testing.expect(t, strings.contains(a, "structure S where\n  m : Mode\n  n : UInt16\n"), a)
    // wrapping arithmetic cannot fault: the result is a plain pair, not an Option
    // (`by` is a Lean keyword, so the parameter is renamed)
    testing.expect(t, strings.contains(a, "def bump (s : S) (u_by : UInt16) : (S × Bool) := Id.run do"), a)
    testing.expect(t, !strings.contains(a, "bump_no_fault"), a)

    testing.expect_value(t, check_lean_text(a, b), Quint_Check.Ok)

    // hand edit of the body, header untouched
    edited, _ := strings.replace_all(a, "100", "101", context.temp_allocator)
    testing.expect(t, edited != a)
    testing.expect_value(t, check_lean_text(edited, b), Quint_Check.Edited)

    // an old extraction next to changed source: the body is intact, the source differs
    other, _, ok3 := lean_text(t, "p.odin", strings.concatenate({src, "\nextra :: proc() -> u8 { return 1 }\n"}, context.temp_allocator))
    testing.expect(t, ok3)
    testing.expect_value(t, check_lean_text(a, other), Quint_Check.Stale)

    testing.expect_value(t, check_lean_text("namespace P\nend P\n", b), Quint_Check.Malformed)
    testing.expect_value(t, check_lean_text("", b), Quint_Check.Malformed)
    // a Quint extraction is not a Lean extraction
    testing.expect_value(t, check_lean_text("// raven-ir extract-quint (raven-ir/1 quint)\n", b), Quint_Check.Malformed)
}

@(test)
test_lean_fault_classification :: proc(t: ^testing.T) {
    src := `package p
@(raven_checked)
add :: proc(a: u8, b: u8) -> u8 { return a + b }
wrapped :: proc(a: u8, b: u8) -> u8 { return a + b }
@(raven_checked)
calls_add :: proc(a: u8) -> u8 { return add(a, 1) }
calls_wrapped :: proc(a: u8) -> u8 { return wrapped(a, 1) }
half :: proc(a: u8) -> u8 { return a / 2 }
unsafe_div :: proc(a: u8, b: u8) -> u8 { return a / b }
`
    text, _, ok := lean_text(t, "p.odin", src)
    testing.expect(t, ok)
    // checked arithmetic and a possibly-zero divisor can fault; a call of a faulting procedure faults
    testing.expect(t, strings.contains(text, "def add (a : UInt8) (b : UInt8) : Option UInt8 := do") ||
        strings.contains(text, "def add (a : UInt8) (b : UInt8) : Option UInt8 := do"), text)
    testing.expect(t, strings.contains(text, ") : Option UInt8 := do\n  let t1 ← (raven_add_u8 a b)"), text)
    testing.expect(t, strings.contains(text, "def add_no_fault"), text)
    testing.expect(t, strings.contains(text, "def calls_add_no_fault"), text)
    testing.expect(t, strings.contains(text, "def unsafe_div_no_fault"), text)
    // wrapping arithmetic, a call of a total procedure and a literal divisor cannot
    testing.expect(t, strings.contains(text, "def wrapped (a : UInt8) (b : UInt8) : UInt8 := Id.run do"), text)
    testing.expect(t, strings.contains(text, "def calls_wrapped (a : UInt8) : UInt8 := Id.run do"), text)
    testing.expect(t, strings.contains(text, "def half (a : UInt8) : UInt8 := Id.run do"), text)
    testing.expect(t, !strings.contains(text, "wrapped_no_fault"), text)
    testing.expect(t, !strings.contains(text, "half_no_fault"), text)
    testing.expect(t, strings.contains(text, "def raven_div_u8"), text)
}

@(test)
test_lean_dead_code_and_redundant_arms_are_not_emitted :: proc(t: ^testing.T) {
    src := `package p
Mode :: enum u8 { A, B }
pick :: proc(x: u8) -> u8 {
    if x > 7 {
        return 1
    } else {
        return 2
    }
    return 33
}
all :: proc(m: Mode) -> u8 {
    switch m {
    case .A: return 1
    case .B: return 2
    case: return 34
    }
    return 35
}
`
    text, _, ok := lean_text(t, "p.odin", src)
    testing.expect(t, ok)
    // Lean rejects `do` elements that cannot be reached, so they are left out
    testing.expect(t, !strings.contains(text, "(33 : UInt8)"), text)
    testing.expect(t, !strings.contains(text, "(34 : UInt8)"), text)
    testing.expect(t, !strings.contains(text, "(35 : UInt8)"), text)
    // a default arm after every member was matched would be a redundant alternative in Lean
    testing.expect(t, !strings.contains(text, "| _ =>"), text)
}

@(test)
test_lean_names_are_mangled_and_collisions_rejected :: proc(t: ^testing.T) {
    src := `package p
Option :: struct { end: u8 }
decide :: proc(match: u8, t1: u8) -> u8 { return match + t1 }
`
    text, _, ok := lean_text(t, "p.odin", src)
    testing.expect(t, ok)
    testing.expect(t, strings.contains(text, "structure T_Option where\n  u_end : UInt8"), text) // `end` is a keyword
    testing.expect(t, strings.contains(text, "def u_decide "), text)
    testing.expect(t, strings.contains(text, "(u_match : UInt8)"), text)
    testing.expect(t, strings.contains(text, "(u_t1 : UInt8)"), text) // t1 is a generated temporary

    // `decide` is renamed to u_decide, which a second procedure already uses
    clash := `package p
decide :: proc(a: u8) -> u8 { return a }
u_decide :: proc(a: u8) -> u8 { return a }
`
    m := load_source("p.odin", clash)
    defer destroy_module(m)
    testing.expect(t, module_ok(m))
    _, diags, ok2 := extract_lean(m, Lean_Options{source_label = "p.odin"}, context.temp_allocator)
    testing.expect(t, !ok2)
    // the procedure and its `_no_fault` obligation both collide
    testing.expect(t, len(diags) >= 1)
    for d in diags {
        testing.expect_value(t, d.code, Diag_Code.E_DUPLICATE_DECL)
    }
    testing.expect_value(t, lean_module_name("gate_controller", context.temp_allocator), "GateController")
    testing.expect_value(t, lean_module_name("list", context.temp_allocator), "ListOdin")
}

@(test)
test_lean_helpers_follow_use :: proc(t: ^testing.T) {
    plain, _, ok := lean_text(t, "p.odin", "package p\nsame :: proc(a: u8, b: u8) -> bool { return a == b }\n")
    testing.expect(t, ok)
    testing.expect(t, !strings.contains(plain, "raven_"), plain)

    wrapped, _, ok2 := lean_text(t, "p.odin", "package p\nadd :: proc(a: u8, b: u8) -> u8 { return a + b }\n")
    testing.expect(t, ok2)
    testing.expect(t, !strings.contains(wrapped, "raven_"), wrapped)

    checked, _, ok3 := lean_text(t, "p.odin", "package p\n@(raven_checked)\nadd :: proc(a: u8, b: u8) -> u8 { return a + b }\n")
    testing.expect(t, ok3)
    testing.expect(t, strings.contains(checked, "def raven_add_u8 (a b : UInt8) : Option UInt8 := if a.toNat + b.toNat < 256 then some (a + b) else none"), checked)
    testing.expect(t, !strings.contains(checked, "raven_sub_"), checked)

    signed, _, ok4 := lean_text(t, "p.odin", "package p\n@(raven_checked)\nsub :: proc(a: i8, b: i8) -> i8 { return a - b }\n")
    testing.expect(t, ok4)
    testing.expect(t, strings.contains(signed, "def raven_sub_i8 (a b : Int8) : Option Int8 := if (-128) ≤ a.toInt - b.toInt ∧ a.toInt - b.toInt ≤ 127"), signed)
}

@(test)
test_lean_gate_controller_extracts :: proc(t: ^testing.T) {
    m := load_path(ROOT + "examples/gate_controller")
    defer destroy_module(m)
    testing.expect(t, module_ok(m))
    faulty := make(map[string]bool, context.temp_allocator)
    text, diags, ok := extract_lean(m, Lean_Options{source_label = "examples/gate_controller"}, context.temp_allocator, &faulty)
    testing.expectf(t, ok, "%v", diags)
    testing.expect(t, strings.contains(text, "namespace GateController\n"))
    testing.expect(t, strings.contains(text, "end GateController\n"))
    for name in ([]string{"safe_to_open", "headroom", "headroom_checked", "next_arm_ticks", "saturating_incr", "init", "enter_fault", "sense", "step", "update", "margin"}) {
        testing.expectf(t, strings.contains(text, strings.concatenate({"def ", name, " "}, context.temp_allocator)), "missing %s", name)
    }
    // pure helpers and init cannot fault, everything that does checked arithmetic can
    for name in ([]string{"safe_to_open", "headroom", "init"}) {
        testing.expectf(t, !faulty[name], "%s should not fault", name)
    }
    for name in ([]string{"headroom_checked", "next_arm_ticks", "saturating_incr", "enter_fault", "sense", "step", "update", "margin"}) {
        testing.expectf(t, faulty[name], "%s should be able to fault", name)
        testing.expectf(t, strings.contains(text, strings.concatenate({"def ", name, "_no_fault "}, context.temp_allocator)), "missing obligation of %s", name)
    }
    // a callee's fault propagates by `←`: the caller never sees a partially updated state
    testing.expect(t, strings.contains(text, "let t1 ← (_root_.GateController.saturating_incr s.faults)"), text)
    testing.expect(t, strings.contains(text, "def step (s : State) (ev : Event) : Option (State × Bool) := do"), text)
    // the source of a fault is named
    testing.expect(t, strings.contains(text, "-- fault site gate_controller.odin:72:12: No_Overflow (u32)"), text)
}

@(test)
test_lean_vectors_are_reproducible :: proc(t: ^testing.T) {
    m := load_path(ROOT + "examples/gate_controller")
    defer destroy_module(m)
    a, ok := lean_vectors(m, "GateController", "proofs.extracted.GateController", 3, 16)
    testing.expect(t, ok)
    b, ok2 := lean_vectors(m, "GateController", "proofs.extracted.GateController", 3, 16)
    testing.expect(t, ok2)
    testing.expect_value(t, a, b)
    c, ok3 := lean_vectors(m, "GateController", "proofs.extracted.GateController", 4, 16)
    testing.expect(t, ok3)
    testing.expect(t, a != c)
    testing.expect(t, strings.contains(a, "import proofs.extracted.GateController\n"))
    testing.expect(t, strings.contains(a, "#guard decide ((GateController.step "))
    testing.expect(t, strings.contains(a, ".isNone\n") || strings.contains(a, "#guard decide"))
    delete(a)
    delete(b)
    delete(c)
}

// fable-lean F1-F4, F8-F11: names that Lean would resolve to something else.
@(test)
test_lean_name_hygiene :: proc(t: ^testing.T) {
    // F1: a type named like the namespace; calls are written from the root
    a, _, ok := lean_text(t, "p.odin", "package gate\nGate :: struct { level: i32 }\nlevel :: proc(g: Gate) -> i32 { return g.level + 1000 }\nuse_level :: proc(g: Gate) -> i32 { return level(g) }\n")
    testing.expect(t, ok)
    testing.expect(t, strings.contains(a, "(_root_.Gate.level g)"), a)
    // F2: a parameter named like the namespace is renamed
    b, _, ok2 := lean_text(t, "p.odin", "package fx\nS :: struct { base: i32 }\nbase :: proc() -> i32 { return 1000 }\nby_param :: proc(Fx: S) -> i32 { return base() + Fx.base }\n")
    testing.expect(t, ok2)
    testing.expect(t, !strings.contains(b, "(Fx : S)"), b)
    // F3: the rename of a shadowing local is itself looked up
    c, _, ok3 := lean_text(t, "p.odin", "package fx\ncapture :: proc(x: i32, a_3: i32) -> i32 {\n a := x\n if x > 0 {\n  a := x * 2\n  return a + a_3\n }\n return a + a_3\n}\n")
    testing.expect(t, ok3)
    testing.expect(t, !strings.contains(c, "let mut a_3 :"), c)
    // F9: non-ASCII names keep the quotes closed
    d, _, ok4 := lean_text(t, "p.odin", "package fx\nf :: proc(x: i32) -> i32 {\n δ := x\n if x > 0 {\n  δ := x * 2\n  return δ + 1\n }\n return δ\n}\n")
    testing.expect(t, ok4)
    testing.expect(t, strings.contains(d, "«δ_") && !strings.contains(d, "»_"), d)
    // F4: a temporary never takes the name of a type
    e, _, ok5 := lean_text(t, "p.odin", "package fx\nt1 :: enum u8 { B, A }\nS :: struct { A: t1, n: i32 }\ntouch :: proc(s: ^S) { s.n += 1 }\nset_a :: proc(s: ^S) { touch(s); s.A = .A }\n")
    testing.expect(t, ok5)
    testing.expect(t, !strings.contains(e, "let t1 :="), e)
    // F8, F10, F11: reserved tokens, generated names, core namespaces
    f, _, ok6 := lean_text(t, "p.odin", "package function\nMode :: enum u8 { Off, ctorElimType }\nsuffices :: proc(sorry: i32) -> i32 { return sorry }\ninstDecidableEqMode :: proc() -> i32 { return 1 }\n")
    testing.expect(t, ok6)
    testing.expect(t, strings.contains(f, "namespace FunctionOdin\n"), f)
    testing.expect(t, strings.contains(f, "def u_suffices") && strings.contains(f, "u_sorry") && strings.contains(f, "u_ctorElimType") && strings.contains(f, "def u_instDecidableEqMode"), f)
    m := load_source("p.odin", "package p\nf :: proc() -> i32 { return 1 }\n", Options{})
    defer destroy_module(m)
    _, diags, ok7 := extract_lean(m, Lean_Options{module_name = "Function", source_label = "p.odin"}, context.temp_allocator)
    testing.expect(t, !ok7 && len(diags) == 1)
}

// F12: a fault site that faults every time is reported, the extraction is kept.
@(test)
test_lean_always_faulting_site_warns :: proc(t: ^testing.T) {
    text, diags, ok := lean_text(t, "p.odin", "package p\nshl_wide :: proc(a: i32) -> i32 { return a << 40 }\ndiv0 :: proc(a: i32) -> i32 { return a / 0 }\nfine :: proc(a: i32) -> i32 { return a << 3 }\n")
    testing.expect(t, ok && text != "")
    testing.expect_value(t, len(diags), 2)
    for d in diags {
        testing.expect_value(t, d.code, Diag_Code.W_ALWAYS_FAULTS)
        testing.expect(t, strings.contains(format_diagnostic(d), "warning[W_ALWAYS_FAULTS]"))
    }
}

// F5: `@(static)` is state that outlives the call.
@(test)
test_static_local_is_refused :: proc(t: ^testing.T) {
    m := load_source("p.odin", "package p\nnext_id :: proc(a: i32) -> i32 {\n @(static) calls: i32\n calls += 1\n return a + calls\n}\n", Options{})
    defer destroy_module(m)
    testing.expect(t, !module_ok(m))
    found := false
    for d in m.diags {
        found = found || d.code == .E_ATTRIBUTE
    }
    testing.expect(t, found)
}
