package fx

// Assignment forms: parallel assignment, blank assignment of a faulting
// expression, compound assignment with every operator, if with an init
// statement.
swap_sub :: proc(a, b: i32) -> i32 {
    x := a
    y := b
    x, y = y, x
    return x - y
}

multi_decl :: proc(a: i32) -> i32 {
    x, y := a + 1, a + 2
    return x * y
}

discard :: proc(a, b: i32) -> i32 {
    _ = a / b
    return 1
}

compound :: proc(a, b: u16) -> u16 {
    x := a
    x += b
    x -= 3
    x *= b
    x /= 7
    x %= 1000
    x |= b
    x &= 0x0FF0
    x ~= a
    x &~= 0x0003
    x <<= 2
    x >>= 1
    return x
}

logic_assign :: proc(a, b: bool) -> bool {
    x := a
    x &&= b
    y := a
    y ||= b
    return x != y
}

if_init :: proc(a: i32) -> i32 {
    if t := a * 2; t > 10 {
        return t
    } else if u := t + 1; u > 5 {
        return u + t
    }
    return 0
}
