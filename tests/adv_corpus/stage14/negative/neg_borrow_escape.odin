package neg

S :: struct {
    a: u32,
    b: u32,
}

f :: proc(s: ^S) -> ^u32 {
    return &s.a
}

// expect: E_BORROW_ESCAPE 8:21
