package corpus

S :: struct { a: u8 }

f :: proc(s: ^S) {
    p := s
    p.a = 1
}

// expect: E_STATE_ALIAS 6:10
