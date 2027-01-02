package corpus

import "raven:spec"

forever :: proc(n: u32) {
    for {
        spec.bound(3)
    }
}

no_measure :: proc(n: u32) -> u32 {
    k: u32 = 0
    for k < n {
        k += 1
    }
    return k
}

c_style :: proc(n: u32) -> u32 {
    k: u32 = 0
    for i: u32 = 0; i < n; i += 1 {
        k += i
    }
    return k
}

uintptr_range :: proc() -> u32 {
    k: u32 = 0
    for i in uintptr(0) ..< 4 {
        k += 1
    }
    return k
}

inclusive :: proc(n: u32) -> u32 {
    k: u32 = 0
    for i in u32(0) ..= n {
        k += i
    }
    return k
}

jumps :: proc(n: u32) -> u32 {
    k: u32 = 0
    for k < n {
        spec.decreases(n - k)
        k += 1
        if k == 2 {
            break
        }
    }
    return k
}

misplaced :: proc(n: u32) -> u32 {
    spec.decreases(n)
    k: u32 = 0
    for k < n {
        spec.decreases(n - k)
        k += 1
        spec.invariant(k <= n)
    }
    return k
}

bad_args :: proc(n: u32) -> u32 {
    k: u32 = 0
    for k < n {
        spec.decreases(n - k)
        spec.decreases(n - k)
        spec.invariant(n)
        spec.bound(0)
        k += 1
    }
    return k
}

// odin-check: fails
// expect: E_LOOP_UNBOUNDED 6:5
// expect: E_LOOP_NO_TERMINATION 13:5
// expect: E_LOOP 21:5
// expect: E_PLATFORM_INT 29:14
// expect: E_LOOP 37:5
// expect: E_SPEC_PLACEMENT 56:5
// expect: E_SPEC_PLACEMENT 61:9
// expect: E_SPEC_INVALID 70:9
// expect: E_SPEC_INVALID 71:24
// expect: E_SPEC_INVALID 72:20
