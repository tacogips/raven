package corpus

S :: struct {
    a: u32,
    b: u32,
}

take :: proc(x: ^u32) -> u32 {
    x^ += 1
    return x^
}

in_expression :: proc(s: ^S) -> u32 {
    return take(&s.a) + 1
}

in_short_circuit :: proc(s: ^S, c: bool) -> bool {
    if c && take(&s.a) > 0 {
        return true
    }
    return false
}

in_tuple :: proc(s: ^S) {
    x: u32
    y: u32
    x, y = take(&s.a), 1
}

// expect: E_STATE_CALL_POSITION 14:12
// expect: E_STATE_CALL_POSITION 18:13
// expect: E_STATE_CALL_POSITION 27:12
