package fx

// Recursion, direct and mutual, has no termination argument in the IR and
// must be refused.

count :: proc(n: u32) -> u32 {
    if n == 0 {
        return 0
    }
    return count(n - 1) + 1
}

even :: proc(n: u32) -> bool {
    if n == 0 {
        return true
    }
    return odd(n - 1)
}

odd :: proc(n: u32) -> bool {
    if n == 0 {
        return false
    }
    return even(n - 1)
}
