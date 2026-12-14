package corpus

S :: struct { a: u8 }

f :: proc(s: ^S) {
    x: u8 = 1
    p := &x
    s.a = x
}

// expect: E_ADDRESS_OF 7:10
