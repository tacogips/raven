package corpus

import "raven:spec"

not_recursive :: proc(n: u32) -> u32 {
    spec.decreases(n)
    return n
}

only_a_bound :: proc(n: u32) -> u32 {
    spec.bound(3)
    return n
}

invariant_up_front :: proc(n: u32) -> u32 {
    spec.invariant(n > 0)
    return n
}

call_in_measure :: proc(n: u32) -> u32 {
    spec.decreases(identity(n))
    if n == 0 {
        return 0
    }
    return call_in_measure(n - 1)
}

identity :: proc(n: u32) -> u32 {
    return n
}

// odin-check: ok
// expect: E_SPEC_PLACEMENT 6:5
// expect: E_SPEC_PLACEMENT 11:5
// expect: E_SPEC_INVALID 16:5
// expect: E_SPEC_INVALID 21:20
