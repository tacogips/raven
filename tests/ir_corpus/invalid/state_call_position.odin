package corpus

S :: struct { a: u8 }

bump :: proc(s: ^S) -> u8 {
    s.a += 1
    return s.a
}

f :: proc(s: ^S) -> u8 {
    return bump(s) + bump(s)
}

// expect: E_STATE_CALL_POSITION 11:12
// expect: E_STATE_CALL_POSITION 11:22
