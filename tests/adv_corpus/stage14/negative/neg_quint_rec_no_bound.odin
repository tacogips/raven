package neg

import "raven:spec"

f :: proc(n: u32) -> u32 {
    spec.decreases(n)
    if n == 0 {
        return 0
    }
    return f(n - 1)
}

// expect: none
// quint-only: E_QUINT_REQUIRES_BOUND
