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

Lengthless :: struct {
    a: [?]u8,
}

// odin-check: fails
// expect: E_ARRAY_LEN 4:13
// expect: E_ARRAY_LEN 8:13
// expect: E_ARRAY_LEN 16:8
