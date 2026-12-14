package fx

// Valid Odin outside the extractable fragment. Every declaration below must be
// refused: none of them has a faithful translation in ir/emit_lean.odin.
// (`@(static)` locals belong here too but are accepted: l16_static_local.)

counter: i32

Meters :: distinct i32

Flags :: bit_set[Dir]

Dir :: enum u8 {
    N,
    S,
}

Pt :: struct {
    x, y: i32,
}

reads_global :: proc(a: i32) -> i32 {
    return a + counter
}

writes_global :: proc(a: i32) -> i32 {
    counter += a
    return counter
}

uses_int :: proc(a: int) -> int {
    return a * 2
}

uses_u128 :: proc(a: u128) -> u128 {
    return a + 1
}

uses_float :: proc(a: f32) -> f32 {
    return a * 2
}

uses_endian :: proc(a: i32be) -> i32be {
    return a + 1
}

uses_rune :: proc(a: rune) -> rune {
    return a + 1
}

uses_distinct :: proc(a: Meters) -> Meters {
    return a + 1
}

uses_bit_set :: proc(f: Flags) -> bool {
    return .N in f
}

loops :: proc(n: i32) -> i32 {
    r: i32 = 0
    for i in 0 ..< n {
        r += i
    }
    return r
}

defers :: proc(s: ^Pt) -> i32 {
    defer s.x = 0
    return s.x
}

two_results :: proc(a: i32) -> (i32, bool) {
    return a, a > 0
}

second_pointer :: proc(s: ^Pt, t: ^Pt) {
    s.x = t.x
}

returns_pointer :: proc(s: ^Pt) -> ^i32 {
    return &s.x
}

array_param :: proc(a: [4]i32) -> i32 {
    return a[0] + a[3]
}

slice_param :: proc(a: []i32) -> i32 {
    return a[0]
}

uninit :: proc(a: i32) -> i32 {
    x: i32 = ---
    if a > 0 {
        x = a
    }
    return x
}

pointer_local :: proc(s: ^Pt) -> i32 {
    p := &s.x
    p^ = 5
    return s.x
}

labelled :: proc(a: i32) -> i32 {
    r := a
    outer: {
        if a > 3 {
            break outer
        }
        r = 9
    }
    return r
}

fallthru :: proc(a: i32) -> i32 {
    r: i32 = 0
    switch a {
    case 1:
        r = 1
        fallthrough
    case 2:
        r += 2
    case:
    }
    return r
}

or_ret :: proc(a: i32) -> (r: i32, ok: bool) {
    return a, true
}

generic :: proc(a: $T) -> T {
    return a
}

cast_ptr :: proc(a: i64) -> i64 {
    return i64(uintptr(a))
}

compound :: proc(a: u8) -> u8 {
    r := a
    r <<= 1
    r %%= 7
    return r
}

assert_call :: proc(a: i32) -> i32 {
    assert(a > 0)
    return a
}
