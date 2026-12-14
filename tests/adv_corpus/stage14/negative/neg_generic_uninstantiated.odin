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

// expect: E_GENERIC_UNINSTANTIATED 3:1
