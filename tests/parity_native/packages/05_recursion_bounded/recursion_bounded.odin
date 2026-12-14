package recursion_bounded

import "raven:spec"

// Stage 11 positive corpus: bounded direct and mutual recursion.
// spec.bound(D) allows at most D nested recursive calls.

@(raven_checked)
gcd_u32 :: proc(a, b: u32) -> u32 {
    spec.decreases(b)
    spec.bound(32)
    if b == 0 {
        return a
    }
    return gcd_u32(b, a % b)
}

@(raven_checked)
is_even_u16 :: proc(n: u16) -> bool {
    spec.decreases(n)
    spec.bound(16)
    if n == 0 {
        return true
    }
    return is_odd_u16(n - 1)
}

@(raven_checked)
is_odd_u16 :: proc(n: u16) -> bool {
    spec.decreases(n)
    spec.bound(16)
    if n == 0 {
        return false
    }
    return is_even_u16(n - 1)
}
