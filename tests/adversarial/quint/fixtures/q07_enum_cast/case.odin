package fx

// Conversions into an enum type, from a runtime integer and from a constant
// that names no member.
Mode :: enum u8 {
    Closed,
    Open,
    Fault,
}

from_int :: proc(x: u8) -> Mode {
    return Mode(x)
}

round_trip :: proc(m: Mode) -> u8 {
    return u8(Mode(u8(m) + 1))
}

no_member :: proc() -> u8 {
    m := Mode(7)
    return u8(m)
}
