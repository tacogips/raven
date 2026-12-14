package adv_case

import "raven:spec"

// F11: with Eval_Options.check_invariants the evaluator evaluates an invariant in exact integers (eval_spec), while
// native Odin (-define:RAVEN_RUNTIME_CHECKS=true) evaluates it with the wrapping arithmetic of its type. eval.odin
// says "Native Odin does the same"; it does not, in both directions.

inv_add :: proc(a: u8) -> u8 {
    i: u8 = 0
    for i < 1 {
        spec.invariant(a + 1 > a)
        spec.bound(2)
        i += 1
    }
    return a
}

inv_sub :: proc(a, b: u32) -> u32 {
    i: u8 = 0
    for i < 1 {
        spec.invariant(a - b > 0)
        spec.bound(2)
        i += 1
    }
    return a
}
