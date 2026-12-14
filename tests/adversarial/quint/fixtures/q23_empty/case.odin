package fx

// Procedures with empty bodies and without results, called as statements; a
// result-less pure procedure whose body can fault.
S :: struct {
    n: u8,
}

noop :: proc(s: ^S) {
}

nothing :: proc() {
}

unit :: proc(a: u8) {
}

chk :: proc(a, b: u8) {
    x := a / b
}

caller :: proc(s: ^S, a: u8) -> u8 {
    noop(s)
    unit(a)
    nothing()
    if a > 3 {
    } else {
    }
    return s.n + a
}

use_chk :: proc(a, b: u8) -> u8 {
    chk(a, b)
    return 1
}
