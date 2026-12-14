package neg

f :: proc() -> u8 {
    a: [1000]u8
    return a[0]
}

// expect: E_ARRAY_LEN 4:9
