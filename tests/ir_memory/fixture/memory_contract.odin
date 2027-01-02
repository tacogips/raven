package memory_fixture

State :: struct {
    digit: u32,
}

push_digit :: proc(s: ^State, digit: u32) {
    s.digit = s.digit * 10 + digit
}

cleanup :: proc(s: ^State, early: bool) -> u32 {
    s.digit = 0
    defer push_digit(s, 1)
    defer push_digit(s, 2)
    {
        defer push_digit(s, 3)
    }
    if early {
        return s.digit
    }
    return 3
}

released :: proc(s: ^State) -> u32 {
    s.digit = 42
    a := new(u32)
    defer free(a)
    b := new(u32)
    defer free(b)
    a^ = 7
    zero := b^
    s.digit += zero
    return a^
}
