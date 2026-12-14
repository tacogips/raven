package fx

// Operator and literal forms outside the plain ones: floored modulo, unary
// plus, cast keyword, transmute, bit operators on bool, literal bases, a field
// of a call result.
P :: struct {
    x: i16,
    y: i16,
}

mk :: proc(a: i16) -> P {
    return P{a, a * 2}
}

fmod :: proc(a, b: i32) -> i32 {
    return a %% b
}

uplus :: proc(a: i32) -> i32 {
    return +a
}

cast_kw :: proc(a: i32) -> u8 {
    return cast(u8)a
}

trans :: proc(a: i8) -> u8 {
    return transmute(u8)a
}

bool_bits :: proc(a, b: bool) -> bool {
    return (a & b) | (a ~ b)
}

lits :: proc(a: i32) -> i32 {
    return a + 0x10 + 0b101 + 0o17 + 1_000 + 'A'
}

call_field :: proc(a: i16) -> i16 {
    return mk(a).x + mk(a + 1).y
}
