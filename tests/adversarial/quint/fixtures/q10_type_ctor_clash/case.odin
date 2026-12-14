package fx

// A struct type whose name equals a generated enum constructor
// (<Enum>_<Member>). Odin sees two unrelated declarations.
Color :: enum u8 {
    Red,
    Green,
}

Color_Red :: struct {
    shade: u8,
}

tint :: proc(c: Color, r: Color_Red) -> u8 {
    if c == .Red {
        return r.shade
    }
    return u8(c)
}
