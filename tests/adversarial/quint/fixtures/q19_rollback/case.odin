package fx

// A state update that faults after it has written to the state. The reference
// semantics (ir/eval.odin: "call_proc commits the new state only when no Fault
// happened") leaves the state unchanged.
S :: struct {
    x: u16,
    y: u16,
}

risky :: proc(s: ^S, d: u16) -> u16 {
    s.x = 7
    s.y = s.y / d
    return s.y
}

outer :: proc(s: ^S, d: u16) -> u16 {
    s.x = 1
    r := risky(s, d)
    s.x += r
    return s.y
}
