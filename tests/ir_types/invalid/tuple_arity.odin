package invalid

bad :: proc() -> u32 {
    a, b := u32(1), u32(2)
    a, b = 3, 4, 5
    return a + b
}
