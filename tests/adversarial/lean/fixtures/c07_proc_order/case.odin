package fx

// Callers are declared before their callees, and the callees can fault: the
// caller has to know that the callee returns an Option.

S :: struct {
    n: u16,
}

top :: proc(a, b: i32) -> i32 {
    return mid(a, b) + 1
}

mid :: proc(a, b: i32) -> i32 {
    return leaf(a, b) * 2
}

upd_top :: proc(s: ^S, d: u16) -> u16 {
    upd_leaf(s, d)
    return s.n + helper(d)
}

helper :: proc(d: u16) -> u16 {
    return 100 % d
}

upd_leaf :: proc(s: ^S, d: u16) {
    s.n = s.n / d
}

leaf :: proc(a, b: i32) -> i32 {
    return a / b
}
