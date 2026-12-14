package neg

f :: proc() -> u32 {
    a := [?]u32{1, 2}
    return a[0]
}

// expect: E_ARRAY_LEN 4:10
