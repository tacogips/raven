package fx

// Names that Lean generates for an inductive type, or for the instances the
// extraction derives, used as ordinary Odin names. Each of the three was
// confirmed on its own. Probed and fine as member or field names: ctorElim
// toCtorIdx_ofNat sizeOf elim default repr injEq ext; as a procedure name:
// instReprMode.

Mode :: enum u8 {
    Off,
    ctorElimType, // Lean generates Mode.ctorElimType
}

Rec :: struct {
    a: i32,
}

// the derived `Inhabited Rec` instance has this name
instInhabitedRec :: proc(r: Rec) -> i32 {
    return r.a
}

// the derived `DecidableEq Mode` instance has this name
instDecidableEqMode :: proc(a, b: Mode) -> bool {
    return a == b
}
