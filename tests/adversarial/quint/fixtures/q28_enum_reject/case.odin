package fx

// Enums the sum-type encoding cannot represent: two members with one value
// (Odin compares them equal, constructors are distinct) and a zero value that
// names no member.
Dup :: enum u8 {
    A = 1,
    B = 1,
    Z = 0,
}

No_Zero :: enum u8 {
    One = 1,
    Two,
}

same :: proc(d: Dup) -> bool {
    return d == .A
}

zero :: proc(a: bool) -> No_Zero {
    r: No_Zero
    if a {
        r = .Two
    }
    return r
}
