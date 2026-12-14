package neg

S :: struct {
    a: u32,
    b: u32,
}

f :: proc(s: ^S) {
    p := &s.a
    q := p
    q^ += 1
}

// expect: E_BORROW_ALIAS 10:10
