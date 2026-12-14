package fx

// Positive control: min / max / clamp at the type boundaries, with crossed
// bounds (lo > hi), unsigned 64-bit and signed 8-bit.

mm_u64 :: proc(a, b, c: u64) -> u64 {
    return min(a, b) + max(b, c) + clamp(a, b, c)
}

mm_i8 :: proc(a, b, c: i8) -> i8 {
    return clamp(min(a, b), max(b, c), c)
}

cl_i8 :: proc(a, lo, hi: i8) -> i8 {
    return clamp(a, lo, hi)
}
