package corpus

f :: proc(x: u8) -> u8 {
    return mystery(x)
}

// odin-check: fails
// expect: E_UNKNOWN_CALL 4:12
