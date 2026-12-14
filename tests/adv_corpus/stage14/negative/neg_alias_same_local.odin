package neg

swap_u32 :: proc(a, b: ^u32) {
    a^, b^ = b^, a^
}

f :: proc() -> u32 {
    x: u32 = 1
    swap_u32(&x, &x)
    return x
}

// expect: E_ALIAS_OVERLAP 9:5
