package invalid

bad :: proc() -> u32 {
    if a := u32(1); a > 0 {}
    return a
}
