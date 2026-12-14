package fx

// Where the result of a state-updating call may go: an existing local, a state
// field the callee also writes, compound assignment, arguments that read the
// state.
S :: struct {
    n: i32,
    m: i32,
}

bump :: proc(s: ^S, d: i32) -> i32 {
    s.n += d
    return s.n * 2
}

assign_local :: proc(s: ^S, d: i32) -> i32 {
    r: i32 = 1
    r = bump(s, d)
    return r + s.n
}

assign_field :: proc(s: ^S, d: i32) -> i32 {
    s.n = bump(s, d)
    return s.n
}

other_field :: proc(s: ^S, d: i32) -> i32 {
    s.m = bump(s, d)
    return s.m + s.n
}

compound_field :: proc(s: ^S, d: i32) -> i32 {
    s.n += bump(s, d)
    return s.n
}

compound_local :: proc(s: ^S, d: i32) -> i32 {
    r := s.n
    r += bump(s, d)
    return r
}

arg_reads :: proc(s: ^S) -> i32 {
    r := bump(s, s.n + s.m)
    return r
}
