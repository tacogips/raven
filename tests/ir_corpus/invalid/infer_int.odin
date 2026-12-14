package corpus

f :: proc(a: u32) -> u32 {
    b: u32 = a
    x := 5
    return b
}

// `x := 5` would silently be the platform-dependent `int`.
// expect: E_INFERRED_INT 5:10
