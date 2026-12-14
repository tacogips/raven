package corpus

// Partial operations: / % << >> carry explicit guards in the IR.
// Bitwise operators are total.

quotient :: proc(a, b: i32) -> i32 {
    return a / b
}

remainder :: proc(a, b: u16) -> u16 {
    return a % b
}

half :: proc(a: i8) -> i8 {
    return a / 2
}

shift_left :: proc(a: u32, n: u8) -> u32 {
    return a << n
}

shift_right :: proc(a: i64, n: u32) -> i64 {
    return a >> n
}

top_byte :: proc(a: u32) -> u8 {
    return u8(a >> 24)
}

mask :: proc(a, b: u16) -> u16 {
    return (a & b) | (a ~ b) | (a &~ b) | ~a
}

set_bit :: proc(x: u8, bit: u8) -> u8 {
    return x | u8(1) << bit
}
