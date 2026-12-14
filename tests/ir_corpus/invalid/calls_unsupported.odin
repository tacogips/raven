package corpus

f :: proc(x: i8) -> i8 {
    return abs(x)
}

g :: proc(x: u8) -> u8 {
    return u8(size_of(u8)) + x
}

// expect: E_UNKNOWN_CALL 4:12
// expect: E_UNKNOWN_CALL 8:15
