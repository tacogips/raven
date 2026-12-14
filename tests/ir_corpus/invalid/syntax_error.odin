package corpus

f :: proc(x: u8) -> u8 {
    return x +
}

// odin-check: fails
// expect: E_PARSE 5:1
