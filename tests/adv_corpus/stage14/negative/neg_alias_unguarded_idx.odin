package neg

S :: struct {
    arr: [4]u32,
}

swap_u32 :: proc(a, b: ^u32) {
    a^, b^ = b^, a^
}

f :: proc(s: ^S, i, j: u32) {
    swap_u32(&s.arr[i], &s.arr[j])
}

// expect: E_ALIAS_OVERLAP 12:5
