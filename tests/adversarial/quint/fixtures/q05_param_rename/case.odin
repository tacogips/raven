package fx

// `x` is a package-level procedure, so a parameter named x is renamed to p_x.
// The procedure below already has a parameter with that name.
x :: proc(a: i32) -> i32 {
    return a + 1
}

sub :: proc(p_x: i32, x: i32) -> i32 {
    return p_x - x
}

sub_rev :: proc(x: i32, p_x: i32) -> i32 {
    return x - p_x
}
