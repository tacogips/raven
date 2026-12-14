package recursion_unbounded

import "raven:spec"

// Stage 11: recursion with a decreasing measure and NO bound.
// Lean extraction succeeds (termination_by b); Quint extraction must fail
// closed with E_QUINT_REQUIRES_BOUND.

@(raven_checked)
gcd_unbounded :: proc(a, b: u32) -> u32 {
    spec.decreases(b)
    if b == 0 {
        return a
    }
    return gcd_unbounded(b, a % b)
}
