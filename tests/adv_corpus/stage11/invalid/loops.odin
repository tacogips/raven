package corpus

import "raven:spec"

no_termination :: proc(n: u32) -> u32 {
    x := n
    for x > 0 {
        x -= 1
    }
    return x
}

infinite :: proc(n: u32) -> u32 {
    for {
        break
    }
    return n
}

range_platform_int :: proc(n: u32) -> u32 {
    k: u32 = 0
    for i in uintptr(0) ..< 4 {
        k += 1
    }
    return k
}

bound_not_constant :: proc(n: u32) -> u32 {
    x := n
    for x > 0 {
        spec.bound(n)
        x -= 1
    }
    return x
}

bound_zero :: proc(n: u32) -> u32 {
    x := n
    for x > 0 {
        spec.decreases(x)
        spec.bound(0)
        x -= 1
    }
    return x
}

spec_mid_body :: proc(n: u32) -> u32 {
    x := n
    for x > 0 {
        spec.decreases(x)
        x -= 1
        spec.invariant(x < n)
    }
    return x
}

range_with_decreases :: proc(n: u32) -> u32 {
    k: u32 = 0
    for i in u32(0) ..< n {
        spec.decreases(n - i)
        k += 1
    }
    return k
}

range_index_written :: proc(n: u32) -> u32 {
    k: u32 = 0
    for i in u32(0) ..< 4 {
        i = 7
        k += 1
    }
    return k
}

break_outside_loop :: proc(n: u32) -> u32 {
    if n > 1 {
        break
    }
    return n
}

// odin-check: fails
// expect: E_LOOP_NO_TERMINATION 7:5
// expect: E_LOOP_UNBOUNDED 14:5
// expect: E_PLATFORM_INT 22:14
// expect: E_NOT_CONST 31:20
// expect: E_SPEC_INVALID 41:20
// expect: E_SPEC_PLACEMENT 52:9
// expect: E_SPEC_INVALID 60:9
// expect: E_LOOP 68:5
// expect: E_BRANCH 77:9
