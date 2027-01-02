package corpus

f :: proc(xs: []u8, a: [3]u8, b: [2]u8, flag: bool) -> u32 {
    n := uintptr(len(xs))
    m := u32(len(7))
    if a == b {
        return 1
    }
    x := a[flag]
    y := a[-1]
    z := flag[0]
    w := xs[1:flag]
    return u32(x) + u32(y) + u32(z) + u32(w[0]) + u32(n) + m
}

// expect: E_PLATFORM_INT 4:10
// odin-check: fails
// expect: E_TYPE_MISMATCH 5:10
// expect: E_TYPE_MISMATCH 6:8
// expect: E_TYPE_MISMATCH 9:12
// expect: E_CONST_RANGE 10:12
// expect: E_TYPE_MISMATCH 11:10
// expect: E_TYPE_MISMATCH 12:15
