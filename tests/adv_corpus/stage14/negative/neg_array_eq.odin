package neg

f :: proc(a, b: [4]u32) -> bool {
    return a + b == b
}

// expect: E_TYPE_MISMATCH 4:12
