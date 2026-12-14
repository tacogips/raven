package neg

import "raven:spec"

f :: proc() -> u32 {
    i: u32 = 0
    for i < 4 {
        spec.decreases(4 - i)
        spec.bound(4)
        i += 1
        spec.invariant(i <= 4)
    }
    return i
}

// expect: E_SPEC_PLACEMENT 11:9
