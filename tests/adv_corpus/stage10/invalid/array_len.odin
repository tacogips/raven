package corpus

Zero :: struct {
    cells: [0]u8,
}

Huge :: struct {
    cells: [257]u8,
}

Edge :: struct {
    cells: [256]u8, // the largest accepted length
}

f :: proc() -> u8 {
    a := [?]u8{1, 2}
    return a[0]
}

// expect: E_ARRAY_LEN 4:13
// expect: E_ARRAY_LEN 8:13
// expect: E_ARRAY_LEN 16:10
