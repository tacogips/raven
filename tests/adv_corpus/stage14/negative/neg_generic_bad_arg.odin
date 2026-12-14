package neg

clamp_t :: proc(x, lo, hi: $T) -> T {
    if x < lo {
        return lo
    }
    if x > hi {
        return hi
    }
    return x
}

ok_use :: proc(a: u32) -> u32 {
    return clamp_t(a, 1, 2)
}

f :: proc(a, b, c: f32) -> f32 {
    return clamp_t(a, b, c)
}

// expect: E_FLOAT 17:20
