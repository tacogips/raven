package neg

S :: struct {
    a: u32,
    b: u32,
}

f :: proc(s: ^S) {
    p := &s.a
    p = &s.b
    p^ += 1
}

// expect: E_BORROW_REBIND 10:5
