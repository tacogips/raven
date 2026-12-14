package neg

import "raven:spec"

f :: proc(n: u32) -> u32 {
    i: u32 = 0
    for i < 4 {
        spec.decreases(4 - i)
        spec.bound(n)
        i += 1
    }
    return i
}

// expect: E_NOT_CONST 9:20
// odin-check: fails
