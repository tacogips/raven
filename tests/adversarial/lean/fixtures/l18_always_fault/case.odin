package fx

// Procedures that fault on every input. The fault is visible in the IR without
// any analysis: a constant shift count >= the width (native Odin defines the
// result as 0; the IR faults by design). The extraction is silent;
// `<proc>_no_fault` is unsatisfiable and every theorem of the form
// `f x = some y -> P` holds vacuously (Vacuous.lean).

W :: 40

shl_wide :: proc(a: i32) -> i32 {
    return a << W
}

shr_wide :: proc(a: u8) -> u8 {
    return a >> 9
}

S :: struct {
    n: u8,
}

// a state update that can never commit
tick :: proc(s: ^S) {
    s.n = shr_wide(s.n) + 1
}
