package fx

// Enum edges: negative and extreme values, an enum-typed constant, a 64-bit
// backing type, conversions that change sign.
E :: enum i8 {
    Lo  = -128,
    Mid = 0,
    Hi  = 127,
}

Big :: enum u64 {
    Z,
    Top = 0xFFFF_FFFF_FFFF_FFFF,
}

DEFAULT :: E.Lo

to_i :: proc(e: E) -> i16 {
    return i16(e) * 2
}

to_u :: proc(e: E) -> u8 {
    return u8(e)
}

sw :: proc(e: E) -> E {
    switch e {
    case .Lo:
        return .Hi
    case .Mid:
        return DEFAULT
    case .Hi:
        return .Lo
    }
    return .Mid
}

is_default :: proc(e: E) -> bool {
    return e == DEFAULT || e != .Hi && i8(e) < 0
}

big :: proc(b: Big) -> u64 {
    return u64(b) - 1
}

big_i :: proc(b: Big) -> i64 {
    return i64(b)
}

pick :: proc(a: bool) -> Big {
    r: Big
    if a {
        r = .Top
    }
    return r
}
