package fx

S :: struct {
    n: i32,
}

bump :: proc(s: ^S, d: i32) -> i32 {
    s.n += d
    return s.n
}

// `_ret` is an ordinary user identifier. `return call(s, ...)` must not
// capture it with a compiler temporary of the same name.
tail :: proc(s: ^S, _ret: i32, c: bool) -> i32 {
    if c {
        return bump(s, _ret)
    } else {
        return bump(s, 1)
    }
}

// Positive control: same procedure with another parameter name.
tail_ok :: proc(s: ^S, delta: i32, c: bool) -> i32 {
    if c {
        return bump(s, delta)
    } else {
        return bump(s, 1)
    }
}
