package fx

// A procedure without parameters, and a caller.
seven :: proc() -> i32 {
    return 7
}

plus :: proc(a: i32) -> i32 {
    return a + seven()
}
