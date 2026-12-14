package neg

import "raven:spec"

even :: proc(n: u32) -> bool {
    spec.decreases(n)
    spec.bound(8)
    if n == 0 {
        return true
    }
    return odd(n - 1)
}

odd :: proc(n: u32) -> bool {
    spec.bound(8)
    if n == 0 {
        return false
    }
    return even(n - 1)
}

// expect: E_RECURSION_NO_MEASURE 14:1
