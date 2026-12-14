package corpus

S :: struct {
    d: [4]u8,
}

bump :: proc(s: ^S, xs: []u8) {
    s.d[0] += xs[0]
}

outer :: proc(s: ^S) {
    bump(s, s.d[:])
}

// expect: E_STATE_ALIAS 12:13
