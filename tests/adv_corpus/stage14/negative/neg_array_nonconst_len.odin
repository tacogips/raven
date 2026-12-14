package neg

f :: proc() -> u32 {
    n: u32 = 4
    a: [n]u32
    return a[0]
}

// expect: E_NOT_CONST 5:9
// odin-check: fails
