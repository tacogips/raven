package fx

// Positive control for the documented fault semantics (eval.odin header).
// Native Odin traps or is undefined here, so the expectation is expected.txt.
S :: struct {
    x: u16,
    y: u16,
}

risky :: proc(s: ^S, d: u16) {
    s.x = 7
    s.y = s.y / d
}

guard :: proc(a, b: u8) -> bool {
    return b != 0 && a / b > 1
}

shl :: proc(a: u8, n: u8) -> u8 {
    return a << n
}

sdiv :: proc(a, b: i8) -> i8 {
    return a / b
}

@(raven_checked)
cadd :: proc(a, b: i8) -> i8 {
    return a + b
}

@(raven_checked)
cneg :: proc(a: u8) -> u8 {
    return -a
}

@(raven_wrap)
wadd :: proc(a, b: i8) -> i8 {
    return a + b
}
