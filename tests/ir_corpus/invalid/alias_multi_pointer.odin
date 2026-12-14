package corpus

S :: struct { a: u8 }

f :: proc(a: ^S, b: ^S) {
    a.a = 1
}

// expect: E_MULTI_POINTER 5:18
