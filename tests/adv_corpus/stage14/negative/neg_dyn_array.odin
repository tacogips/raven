package neg

f :: proc() -> u32 {
    a: [dynamic]u32
    return 0
}

// expect: E_DYN_ARRAY 4:8
