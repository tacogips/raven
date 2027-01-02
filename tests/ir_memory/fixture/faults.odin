package memory_fixture

dead_write :: proc(s: ^State) {
    s.digit = 42
    p := new(u32)
    free(p)
    p^ = 5
}

dead_resize :: proc(s: ^State) {
    s.digit = 42
    a := make([dynamic]u32, 1)
    delete(a)
    resize(&a, 2)
}

double_delete :: proc(s: ^State) {
    s.digit = 42
    a := make([]u32, 1)
    delete(a)
    delete(a)
}

leak_return :: proc(s: ^State) -> u32 {
    s.digit = 42
    p := new(u32)
    return p^
}

null_read :: proc(s: ^State) -> u32 {
    s.digit = 42
    p: ^u32 = nil
    return p^
}

negative_index :: proc(s: ^State) -> u32 {
    s.digit = 42
    a := make([]u32, 1)
    defer delete(a)
    index: i8 = -1
    return a[index]
}

past_end :: proc(s: ^State) -> u32 {
    s.digit = 42
    a := make([dynamic]u32, 2)
    defer delete(a)
    resize(&a, 1)
    return a[1]
}

too_large :: proc(s: ^State) {
    s.digit = 42
    n: u8 = 9
    a := make([]u32, n)
    defer delete(a)
}

first_fault :: proc(s: ^State, divisor: u32) -> u32 {
    s.digit = 42
    p := new(u32)
    defer free(p)
    free(p)
    return 5 / divisor
}

failed_callee :: proc(s: ^State) -> u32 {
    s.digit = 42
    defer push_digit(s, 7)
    return dead_read(s)
}
