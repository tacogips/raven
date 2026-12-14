package fx

// The parameter x collides with the package constant x, so the extractor
// renames it to p_x. p_x is itself a package constant that the body uses.
x :: 5
p_x :: 100

add :: proc(x: i32) -> i32 {
    return x + p_x
}

// control: no parameter is renamed
plain :: proc(y: i32) -> i32 {
    return y + p_x + x
}
