package fx

// Positive control for `--checked` (see meta): procedures without an attribute
// fault on overflow, @(raven_wrap) keeps wrapping.
C :: struct {
    t: i16,
}

add :: proc(a, b: u8) -> u8 {
    return a + b
}

@(raven_wrap)
wadd :: proc(a, b: u8) -> u8 {
    return a + b
}

neg :: proc(a: i32) -> i32 {
    return -a
}

scale :: proc(s: ^C, k: i16) -> i16 {
    s.t = s.t * k
    return s.t
}

mix :: proc(a, b: u8) -> u8 {
    return wadd(a, b) / 2 + add(a / 2, b / 2)
}
