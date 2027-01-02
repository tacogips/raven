package memory_fixture

dead_read :: proc(s: ^State) -> u32 {
    s.digit = 42
    p := new(u32)
    free(p)
    return p^
}

double_release :: proc(s: ^State) {
    s.digit = 42
    p := new(u32)
    defer free(p)
    free(p)
}

leak_exit :: proc(s: ^State) {
    s.digit = 42
    a := make([dynamic]u32, 1)
    resize(&a, 0)
}
