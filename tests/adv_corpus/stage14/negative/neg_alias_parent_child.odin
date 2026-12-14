package neg

S :: struct {
    a: u32,
    b: u32,
}

pair :: proc(p: ^S, q: ^u32) {
    q^ += p.a
}

f :: proc(s: ^S) {
    pair(s, &s.a)
}

// expect: E_ALIAS_OVERLAP 13:5
