package neg

f :: proc(n: u32) -> u32 {
    if n == 0 {
        return 0
    }
    return f(n - 1)
}

// expect: E_RECURSION_NO_MEASURE 3:1
