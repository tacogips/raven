package fx

// Inside an enum body Odin resolves `A` to the member declared above, not to
// the package-level constant of the same name.
A :: 10

E :: enum u8 {
    A = 1,
    B = A + 1,
    C,
}

eb :: proc() -> u8 {
    return u8(E.B)
}

ec :: proc() -> u8 {
    return u8(E.C)
}

is_b :: proc(x: u8) -> bool {
    switch x {
    case u8(E.B):
        return true
    case:
        return false
    }
}

// Positive control: member values from an unrelated package constant.
BASE :: 20

F :: enum u8 {
    P = BASE,
    Q = BASE + 5,
    R,
}

fr :: proc() -> u8 {
    return u8(F.R)
}
