package adv_case

import "raven:spec"

S :: struct {
    n: u32,
}

step :: proc(s: ^S) -> bool {
    if s.n == 0 {
        return false
    }
    s.n -= 1
    if step(s) {
        return true
    }
    return true
}

again :: proc(n: u32) -> bool {
    i: u32 = 0
    for i < n && again(n - 1) {
        spec.bound(4)
        i += 1
    }
    return true
}
