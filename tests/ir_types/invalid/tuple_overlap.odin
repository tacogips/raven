package invalid

bad :: proc() -> u32 {
    a := [2]u32{1, 2}
    a[0], a[0] = 3, 4
    return a[0]
}
