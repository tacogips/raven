package invariants

import "raven:spec"

// Extracted with --check-invariants: a false invariant is Invariant_Violation
// in both backends, at the same iteration (native Odin does not check it, so
// the two backends are compared with each other).

Acc :: struct {
    log: [4]u32,
    n:   u32,
}

inv_loop :: proc(n: i8) -> i32 {
    acc: i32 = 0
    i := n
    for i != 0 {
        spec.invariant(acc < 10)
        spec.decreases(i)
        spec.bound(8)
        acc += i32(i)
        i -= 1
    }
    return acc
}

// the invariant reads the state and an array element; it must not be
// evaluated when the loop is not entered, and its own index fault counts
inv_state :: proc(s: ^Acc, k: u32) -> u32 {
    i: u32 = 0
    for i < k {
        spec.invariant(s.log[i] <= s.n)
        spec.invariant(i < 3)
        spec.decreases(k - i)
        spec.bound(6)
        s.log[i] += 1
        s.n += 1
        i += 1
    }
    return i
}
