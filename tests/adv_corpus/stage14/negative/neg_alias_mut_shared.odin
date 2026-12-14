package neg

S :: struct {
    a: u32,
    b: u32,
}

mix :: proc(x: ^u32, #by_ptr c: S) {
    x^ += c.b
}

f :: proc(s: ^S) {
    mix(&s.a, s^)
}

// expect: E_ALIAS_OVERLAP 13:5
