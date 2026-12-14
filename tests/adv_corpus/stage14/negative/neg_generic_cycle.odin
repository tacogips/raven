package neg

Box :: struct($T: typeid) {
    v: T,
}

grow :: proc(x: $T, n: u32) -> u32 {
    return grow(Box(T){x}, n)
}

f :: proc() -> u32 {
    return grow(u8(1), 3)
}

// expect: E_MONO_CYCLE 8:12
// odin-check: fails
