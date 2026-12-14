package corpus

import "raven:spec"

// Recursion without a measure, and recursive groups that disagree on their
// bound. (Other kinds of error in the same file would hide these: the recursion
// check only runs on a call graph that lowered cleanly.)

no_measure :: proc(n: u32) -> u32 {
    if n == 0 {
        return 0
    }
    return no_measure(n - 1)
}

bound_only :: proc(n: u32) -> u32 {
    spec.bound(4)
    if n == 0 {
        return 0
    }
    return bound_only(n - 1)
}

even :: proc(n: u32) -> bool {
    spec.decreases(n)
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

lo_side :: proc(n: u32) -> u32 {
    spec.decreases(n)
    spec.bound(4)
    if n == 0 {
        return 0
    }
    return hi_side(n - 1)
}

hi_side :: proc(n: u32) -> u32 {
    spec.decreases(n)
    spec.bound(5)
    if n == 0 {
        return 0
    }
    return lo_side(n - 1)
}

// odin-check: ok
// expect: E_RECURSION_NO_MEASURE 9:1
// expect: E_RECURSION_NO_MEASURE 16:1
// expect: E_RECURSION_NO_MEASURE 32:1
// expect: E_SPEC_INVALID 48:1
