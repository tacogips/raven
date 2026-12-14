package corpus

// A generic body is checked once per instance, with T replaced by the concrete type: fixed_acc is
// fine for u32 and wrong for u8. Unsupported generic features stay rejected with their own codes.
// odin-check: fails
// expect: E_TYPE_MISMATCH 14:5
// expect: E_UNSUPPORTED_SYNTAX 28:10
// expect: E_GENERIC_SPEC 30:24
// expect: E_WHEN 35:5
// expect: E_UNSUPPORTED_TYPE 45:33

fixed_acc :: proc(xs: [3]$T) -> u32 {
    acc: u32 = 0
    acc += xs[0]
    return acc
}

wide :: proc(x: [3]u32) -> u32 {
    return fixed_acc(x)
}

narrow :: proc(x: [3]u8) -> u32 {
    return fixed_acc(x)
}

add_a :: proc(a, b: u32) -> u32 { return a + b }
add_b :: proc(a, b: u16) -> u16 { return a + b }
group :: proc{add_a, add_b}

apply_poly :: proc($F: proc(u32) -> u32, x: u32) -> u32 {
    return x
}

by_type :: proc(x: $T) -> u32 {
    when T == u32 {
        return 1
    }
    return 0
}

use_by_type :: proc(x: u32) -> u32 {
    return by_type(x)
}

runtime_type :: proc(x: u32, t: typeid) -> u32 {
    return x
}
