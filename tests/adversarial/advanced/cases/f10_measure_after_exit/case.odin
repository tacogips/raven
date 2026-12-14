package adv_case

import "raven:spec"

// F10: Odin evaluates `spec.decreases(m)` once per iteration, at the top of the body. The evaluator evaluates m a
// second time after the post statements, also after the last iteration, in a state the loop condition no longer
// admits. A measure that is only defined while the condition holds faults there: a terminating, trap-free native
// loop is reported as Div_By_Zero / Index_OOB.

meas_div :: proc(n: u32) -> u32 {
    i: u32 = 0
    for i < n {
        spec.decreases((n - i) + 0 * (10 / (n - i)))
        i += 1
    }
    return i
}

meas_index :: proc(xs: []u32) -> u32 {
    n := u32(len(xs))
    i: u32 = 0
    for i < n {
        spec.decreases((n - i) + 0 * xs[i])
        i += 1
    }
    return i
}

// control
meas_plain :: proc(n: u32) -> u32 {
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        i += 1
    }
    return i
}
