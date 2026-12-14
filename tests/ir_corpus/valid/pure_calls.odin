package corpus

// Acyclic calls between pure procedures, constants and the whitelisted builtins.

SCALE :: 10
OFFSET :: i32(-5)
LIMIT :: u16(1000)

scale :: proc(x: u16) -> u16 {
    return min(x * SCALE, LIMIT)
}

offset :: proc(x: u16) -> i32 {
    return i32(scale(x)) + OFFSET
}

lo_hi :: proc(a, b: u8) -> u8 {
    return max(a, b) - min(a, b)
}

squash :: proc(x: i32) -> i32 {
    return clamp(x, -100, 100)
}

pipeline :: proc(x: u16) -> i32 {
    y := offset(x)
    return squash(y) + squash(-y)
}
