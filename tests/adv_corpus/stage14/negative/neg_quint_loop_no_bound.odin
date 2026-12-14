package neg

import "raven:spec"

f :: proc(n: u32) -> u32 {
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        i += 1
    }
    return i
}

// expect: none
// quint-only: E_QUINT_REQUIRES_BOUND
