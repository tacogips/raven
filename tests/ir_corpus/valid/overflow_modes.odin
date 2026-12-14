package corpus

// Explicit overflow modes: wrapping by default, @(raven_checked) turns + - * and
// unary - into operations with a no_overflow obligation, @(raven_wrap) opts out.

wrap_add :: proc(a, b: u8) -> u8 {
    return a + b
}

@(raven_checked)
checked_add :: proc(a, b: u8) -> u8 {
    return a + b
}

@(raven_checked)
checked_sub :: proc(a, b: i32) -> i32 {
    return a - b
}

@(raven_checked)
checked_mul :: proc(a, b: u16) -> u16 {
    return a * b
}

@(raven_checked)
checked_neg :: proc(a: i16) -> i16 {
    return -a
}

@(raven_wrap)
explicit_wrap :: proc(a, b: u64) -> u64 {
    return a * b + 1
}

@(raven_checked)
accumulate :: proc(a, b, c: u32) -> u32 {
    total := a + b
    total += c
    return total
}
