package fx

S :: struct {
    n: i32,
}

bump :: proc(s: ^S, d: i32) -> i32 {
    s.n += d
    return s.n
}

// The inner `x` is declared by a state-update call whose argument is the
// OUTER `x`. Odin resolves the right-hand side before the new name is in scope.
shadow_infer :: proc(s: ^S, x: i32) -> i32 {
    if x > 0 {
        x := bump(s, x)
        return x
    }
    return 0
}

shadow_typed :: proc(s: ^S, x: i32) -> i32 {
    {
        x: i32 = bump(s, x)
        return x
    }
}

// Positive control: the same shape through a plain (non-update) initialiser.
shadow_plain :: proc(s: ^S, x: i32) -> i32 {
    {
        x: i32 = x + s.n
        return x
    }
}
