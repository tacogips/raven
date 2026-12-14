package assignment_order

State :: struct {
    data: [2]u32,
}

// If index >= 2, both the target and the division would fault.
// Resolving the target must report Index_OOB before Div_By_Zero.
@(raven_checked)
store :: proc(s: ^State, index, divisor: u32) {
    d := divisor
    if index >= 2 {
        d = 0
    }
    s.data[index] = 42 / d
}
