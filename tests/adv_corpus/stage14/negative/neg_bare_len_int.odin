package neg

f :: proc(xs: []u32) -> u32 {
    n := uintptr(len(xs))
    return u32(n)
}

// expect: E_PLATFORM_INT 4:10
