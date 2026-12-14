package corpus

S :: struct { a: u8 }

mismatch :: proc(a: u8, b: u16) -> u8 {
    return a + b
}

range :: proc() -> u8 {
    x: u8 = 300
    return x
}

noret :: proc(a: u8) -> u8 {
    if a > 1 {
        return 1
    }
}

arity :: proc(a: u8) -> u8 {
    return arity2(a, a)
}

arity2 :: proc(a: u8) -> u8 {
    return a
}

unknown :: proc() -> u8 {
    return nothing
}

field :: proc(s: S) -> u8 {
    return s.zzz
}

// odin-check: fails
// expect: E_TYPE_MISMATCH 6:12
// expect: E_CONST_RANGE 10:13
// expect: E_MISSING_RETURN 14:1
// expect: E_ARITY 21:12
// expect: E_UNKNOWN_IDENT 29:12
// expect: E_UNKNOWN_FIELD 33:14
