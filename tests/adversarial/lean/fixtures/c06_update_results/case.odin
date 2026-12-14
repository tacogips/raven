package fx

// Results of state-update calls in several positions: `return f(s)` in more
// than one branch, a destination declared before the branch and assigned in
// it, a destination declared inside a branch, a call in a switch case.

Kind :: enum u8 {
    A,
    B,
    C,
}

S :: struct {
    n: i32,
    k: Kind,
}

bump :: proc(s: ^S, by: i32) -> i32 {
    s.n += by
    return s.n
}

two_returns :: proc(s: ^S, x: i32) -> i32 {
    if x > 0 {
        return bump(s, x)
    }
    return bump(s, 1)
}

three_returns :: proc(s: ^S, x: i32) -> i32 {
    switch s.k {
    case .A:
        return bump(s, x)
    case .B:
        s.k = .C
        return bump(s, 2)
    case .C:
    }
    return bump(s, 3)
}

outer_dest :: proc(s: ^S, x: i32) -> i32 {
    r: i32 = -1
    if x > 0 {
        r = bump(s, x)
    } else {
        t := bump(s, 5)
        u := bump(s, 1)
        r = t + u
    }
    return r + s.n
}

twice :: proc(s: ^S, x: i32) -> i32 {
    a := bump(s, x)
    a = bump(s, a)
    b := bump(s, a)
    return a + b
}
