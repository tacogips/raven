package corpus

S :: struct { a: u8 }

escape :: proc(s: ^S) -> ^S {
    return s
}

late :: proc(x: u8, s: ^S) {
    s.a = x
}

raw :: proc(p: ^u32) {
    p^ = 1
}

// expect: E_STATE_ESCAPE 5:26
// expect: E_STATE_PARAM_POSITION 9:21
// expect: E_RAW_POINTER 13:16
