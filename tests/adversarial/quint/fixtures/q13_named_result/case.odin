package fx

// Named results with a bare return, and a ternary expression.
named :: proc(a: i32) -> (r: i32) {
    r = a + 1
    if a > 5 {
        r = r * 2
        return
    }
    return
}

tern :: proc(a, b: i32) -> i32 {
    return a if a > b else b
}

tern_c :: proc(a, b: i32) -> i32 {
    return a > b ? a - b : b - a
}
