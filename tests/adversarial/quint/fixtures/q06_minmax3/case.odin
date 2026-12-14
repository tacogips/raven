package fx

// Odin's min and max are variadic.
min3 :: proc(a, b, c: i32) -> i32 {
    return min(a, b, c)
}

max3 :: proc(a, b, c: i32) -> i32 {
    return max(a, b, c)
}

max4 :: proc(a, b, c, d: i32) -> i32 {
    return max(a, b, c, d)
}

min2 :: proc(a, b: i32) -> i32 {
    return min(a, b)
}
