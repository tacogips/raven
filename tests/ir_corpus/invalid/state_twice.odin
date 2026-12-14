package corpus

S :: struct { a: u8 }

two :: proc(s: ^S, t: u8) {
    s.a = t
}

f :: proc(s: ^S) {
    two(s, s)
}

// Passing the pointer twice cannot type check in Odin; the IR frontend names it precisely.
// odin-check: fails
// expect: E_STATE_TWICE 10:12
