package corpus

// Inference failures. Conflicting bindings are errors in Odin too; an argument list made only of
// untyped constants is valid Odin (T defaults to the platform int) but leaves T undetermined here.
// odin-check: fails
// expect: E_TYPE_MISMATCH 27:23
// expect: E_TYPE_MISMATCH 31:23
// expect: E_GENERIC_SPEC 35:12
// expect: E_ARITY 39:12
// expect: E_TYPE_MISMATCH 43:23

clamp_t :: proc(x, lo, hi: $T) -> T {
    if x < lo {
        return lo
    }
    if x > hi {
        return hi
    }
    return x
}

Box :: struct($T: typeid) {
    v: T,
}

conflict :: proc(a: u32, b: u16) -> u32 {
    return clamp_t(a, b, a)
}

mixed_bool :: proc(a: u32) -> u32 {
    return clamp_t(a, true, a)
}

only_untyped :: proc() -> u32 {
    return clamp_t(1, 2, 3)
}

arity :: proc(a: u32) -> u32 {
    return clamp_t(a, a)
}

wrong_box :: proc(a: u32, b: Box(u16)) -> u32 {
    return clamp_t(a, b.v, a)
}
