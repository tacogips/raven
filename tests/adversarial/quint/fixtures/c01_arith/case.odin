package fx

// Positive control: division, remainder, shifts, bit operations, conversions
// and wrapping at the type boundaries. Every call in calls.tsv is defined in
// native Odin (no trap), so native output is the oracle.

sdiv8 :: proc(a, b: i8) -> i8 {
    return a / b
}

srem8 :: proc(a, b: i8) -> i8 {
    return a % b
}

sdiv64 :: proc(a, b: i64) -> i64 {
    return a / b
}

srem64 :: proc(a, b: i64) -> i64 {
    return a % b
}

udiv64 :: proc(a, b: u64) -> u64 {
    return a / b
}

urem64 :: proc(a, b: u64) -> u64 {
    return a % b
}

divc :: proc(a: i32) -> i32 {
    return a / -3 + a % -3
}

shl8 :: proc(a: i8, n: u8) -> i8 {
    return a << n
}

shr8 :: proc(a: i8, n: u8) -> i8 {
    return a >> n
}

shl64 :: proc(a: u64, n: u64) -> u64 {
    return a << n
}

shr64 :: proc(a: i64, n: u64) -> i64 {
    return a >> n
}

ushr64 :: proc(a: u64, n: u64) -> u64 {
    return a >> n
}

mul64 :: proc(a, b: u64) -> u64 {
    return a * b
}

smul64 :: proc(a, b: i64) -> i64 {
    return a * b
}

neg8 :: proc(a: i8) -> i8 {
    return -a
}

not8 :: proc(a: i8) -> i8 {
    return ~a
}

notu16 :: proc(a: u16) -> u16 {
    return ~a
}

bits :: proc(a, b: i16) -> i16 {
    return (a & b) | (a ~ b) &~ 0x0F0F
}

andnot64 :: proc(a, b: u64) -> u64 {
    return a &~ b
}

xor64 :: proc(a, b: i64) -> i64 {
    return a ~ b
}

conv :: proc(a: i64) -> i64 {
    return i64(u8(a)) + i64(i16(a)) + i64(u32(a))
}

sign_cast :: proc(a: u64) -> i64 {
    return i64(a)
}

unsign_cast :: proc(a: i8) -> u64 {
    return u64(a)
}

narrow :: proc(a: u16) -> i8 {
    return i8(a)
}

precedence :: proc(a, b, c: i32) -> i32 {
    return a - b - c * a % 7 + (a << 2 >> 1) / 3
}

mm :: proc(a, b, c: i16) -> i16 {
    return min(a, b) + max(b, c) + clamp(a, b, c)
}

sub_u8 :: proc(a, b: u8) -> u8 {
    return a - b
}
