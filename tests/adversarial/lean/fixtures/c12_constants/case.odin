package fx

// Positive control: constant expressions the Odin checker folds, literal
// forms, typed and untyped constants, constants at the type boundaries.

BIG :: 1 << 40
THIRD :: BIG / 3
NEG_DIV :: -7 / 2
NEG_REM :: -7 % 3
MASK :: 0xFF_00
BITS :: 0b1010
OCT :: 0o17
TOP: u64 : 0xFFFF_FFFF_FFFF_FFFF
LOW: i64 : -0x8000_0000_0000_0000
SMALL: i8 : -128
FLAG :: true
WIDE :: 300

consts :: proc(a: i64) -> i64 {
    return a + BIG + THIRD + NEG_DIV + NEG_REM + MASK + BITS + OCT
}

extremes :: proc(a: u64) -> u64 {
    return (a ~ TOP) + u64(i64(a) | LOW) + u64(i8(a) & SMALL)
}

folded :: proc(a: i32) -> i32 {
    return a + (WIDE * 2 - 1) / 7 + (1 << 4) + (-WIDE % 7)
}

wrap_const :: proc(a: u8) -> u8 {
    return a + u8(WIDE & 0xFF) + 255
}

flag :: proc(a: bool) -> bool {
    return a == FLAG || !FLAG
}

unary_plus :: proc(a: i16) -> i16 {
    return +a - -a + ~a
}

cast_forms :: proc(a: i64) -> i64 {
    return i64(cast(i8)a) + i64((u16)(a)) + i64(i32(a))
}

