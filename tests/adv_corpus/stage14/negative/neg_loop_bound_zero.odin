package neg

import "raven:spec"

f :: proc() -> u32 {
    i: u32 = 0
    for i < 4 {
        spec.decreases(4 - i)
        spec.bound(0)
        i += 1
    }
    return i
}

// expect: E_SPEC_INVALID 9:20
