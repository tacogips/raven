package neg

f :: proc() -> u32 {
    a: [0]u32
    return u32(len(a))
}

// expect: E_ARRAY_LEN 4:9
