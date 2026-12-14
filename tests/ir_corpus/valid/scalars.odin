package corpus

// Every fixed-width integer type, typed constants and explicit conversions.

U8_MAX :: u8(255)
I8_MIN :: i8(-128)
BIG :: u64(0xFFFF_FFFF_FFFF_FFFF)
LOW :: i64(-9223372036854775808)

widen :: proc(a: u8, b: i8, c: u16, d: i16) -> i64 {
    return i64(a) + i64(b) + i64(c) + i64(d)
}

narrow :: proc(x: u64) -> u8 {
    return u8(x)
}

reinterpret :: proc(x: i32) -> u32 {
    return u32(x)
}

mix :: proc(a: u32, b: i32) -> i64 {
    return i64(a) - i64(b)
}

limits :: proc(a: u8, b: i8, c: u64, d: i64) -> bool {
    return a == U8_MAX || b == I8_MIN || c == BIG || d == LOW
}

hex_literals :: proc(x: u32) -> u32 {
    return x & 0xFF00_FF00 | 0b1010 | 0o17
}
