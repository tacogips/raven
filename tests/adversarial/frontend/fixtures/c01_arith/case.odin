package fx

// Positive control: operator precedence, wrapping, conversions, shifts,
// 64-bit extremes, constant folding and compound assignment.
MASK :: u16(0xFF00)
K :: 300

prec :: proc(a, b, c: i32) -> i32 {
    return a + b * c - a / c % 7 | b & c ~ a &~ 3
}

logic :: proc(a, b: i32, f: bool) -> bool {
    return !f == (a < b) && a != b || b >= 3
}

neg :: proc(x: i8) -> i8 {
    return -x * 3 + ~x
}

unary_u :: proc(x: u8) -> u8 {
    return -x + ~x
}

cast1 :: proc(x: i64) -> u16 {
    return cast(u16)x * 3 + u16(i8(x))
}

cast2 :: proc(x: i8) -> u64 {
    return u64(x) + u64(u8(x))
}

shifts :: proc(x: u64, n: u8) -> u64 {
    r: u64 = 1 << n
    return x >> n | r | x << n
}

sar :: proc(x: i32, n: u32) -> i32 {
    return x >> n
}

mul64 :: proc(a, b: u64) -> u64 {
    return a * b + a / 3 % 1000
}

smul :: proc(a, b: i64) -> i64 {
    return a * b - a
}

divrem :: proc(a, b: i16) -> i16 {
    return a / b * 100 + a % b
}

mm :: proc(a, b: i8) -> i8 {
    return min(a, b) - max(a, 5)
}

consts :: proc(x: u16) -> u16 {
    return (x & MASK) + K + (1 << 4) + u16(-7 / 2 + 10) + 0x_ff + 0b101 + 0o17 + 0z1b + 1_000
}

fold :: proc() -> i64 {
    return -7 % 3 + 7 % -3 + (-1 << 3) + (-9 >> 1) + (-1 & 0xFF) + (-2 | 1) + (-1 ~ 5) + (5 &~ -2) + min(3, -2) + max(4, 9)
}

big :: proc() -> u64 {
    return (1 << 64) - 1
}

compound :: proc(x: u8, y: u8) -> u8 {
    r := x
    r += y
    r *= 3
    r -= 200
    r /= 3
    r %= 50
    r <<= 1
    r |= 1
    r ~= y
    r &= 0x7F
    r >>= 1
    r &~= 2
    return r
}
