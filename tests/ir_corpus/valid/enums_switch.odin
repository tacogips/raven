package corpus

// Enums with explicit and sequential values, exhaustive switches over enums and integers.

Color :: enum u8 {
    Red,
    Green = 4,
    Blue,
}

Signed :: enum i16 {
    Neg  = -2,
    Zero = 0,
    Pos  = 2,
}

to_code :: proc(c: Color) -> u8 {
    switch c {
    case .Red:
        return 1
    case .Green:
        return 2
    case .Blue:
        return 3
    }
    return 0
}

next :: proc(c: Color) -> Color {
    switch c {
    case .Red:
        return .Green
    case .Green:
        return Color.Blue
    case .Blue:
        return .Red
    }
    return .Red
}

// Odin needs #partial for a default case in an enum switch; the IR still treats
// the switch as exhaustive because the default covers every other member.
sign_of :: proc(s: Signed) -> i16 {
    #partial switch s {
    case .Neg:
        return -1
    case .Zero:
        return 0
    case:
        return 1
    }
}

bucket :: proc(n: u16) -> u8 {
    switch n {
    case 0:
        return 0
    case 1, 2, 3:
        return 1
    case:
        return 2
    }
}

is_primary :: proc(c: Color) -> bool {
    return c == .Red || c == .Blue
}

as_number :: proc(c: Color) -> u32 {
    return u32(c)
}
