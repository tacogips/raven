package adv_case

import "raven:spec"

// F9: `spec.invariant(e)` is a real call in Odin: e is evaluated on every iteration, also without
// -define:RAVEN_RUNTIME_CHECKS. An invariant whose evaluation traps (division, index) stops the native program.
// The evaluator skips invariants unless Eval_Options.check_invariants is set, so the default semantics return a
// result where the compiled program dies.

inv_div :: proc(n, d: u32) -> u32 {
    i: u32 = 0
    for i < n {
        spec.invariant(100 / d > 0)
        spec.decreases(n - i)
        i += 1
    }
    return i
}

inv_index :: proc(xs: []u32) -> u32 {
    n := u32(len(xs))
    i: u32 = 0
    for i < n {
        spec.invariant(xs[i + 1] >= xs[i])
        spec.decreases(n - i)
        i += 1
    }
    return i
}
