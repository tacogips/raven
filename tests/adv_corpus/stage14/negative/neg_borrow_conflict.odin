package neg

S :: struct {
    a: u32,
    b: u32,
}

f :: proc(s: ^S) {
    p := &s.a
    s.a = 1
    p^ += 1
}

// expect: E_BORROW_CONFLICT 10:5
