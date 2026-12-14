package fault_order

// Two operands of one statement can both trap. Native Odin traps on the one it
// evaluates first; the fault kind of the model must be that one.

Box :: struct {
    a: [4]u32,
    n: u32,
}

pair :: proc(x, y: u32) -> u32 {
    return x * 10 + y
}

first :: proc(xs: []u32) -> u32 {
    return xs[0]
}

place_vs_value :: proc(b: ^Box, i, d: u32) {
    b.a[i] = 100 / d
}

compound_pv :: proc(b: ^Box, i, d: u32) {
    b.a[i] += 100 / d
}

two_operands :: proc(b: Box, i, d: u32) -> u32 {
    return b.a[i] + 100 / d
}

two_operands_rev :: proc(b: Box, i, d: u32) -> u32 {
    return 100 / d + b.a[i]
}

nested_idx :: proc(b: Box, i, d: u32) -> u32 {
    return b.a[b.a[i] / d]
}

call_args :: proc(b: Box, i, d: u32) -> u32 {
    return pair(b.a[i], 100 / d)
}

idx_slice :: proc(b: ^Box, i, lo: u32) -> u32 {
    return b.a[i] + first(b.a[lo:])
}

slice_div :: proc(b: ^Box, lo, d: u32) -> u32 {
    return first(b.a[lo:]) / d
}

local_then :: proc(b: ^Box, i, d: u32) -> u32 {
    b.n = 100 / d
    b.a[i] = b.n
    return b.n
}
