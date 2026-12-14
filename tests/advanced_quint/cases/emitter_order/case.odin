package emitter_order

import "raven:spec"

Pair :: struct { a: u32, b: u32 }
@(raven_checked)
bump :: proc(xs: []u32) -> u32 {
    xs[0] = 99
    return 7
}
@(raven_checked)
make_pair :: proc(arr: [2]u32) -> Pair {
    x := arr
    return Pair{b = bump(x[:]), a = x[0]}
}

@(raven_checked)
inv_div_zero :: proc(n: u32) -> u32 {
    i := n
    for i > 0 {
        spec.invariant(10 / (i - i) == 0)
        spec.decreases(i)
        spec.bound(4)
        i -= 1
    }
    return i
}
@(raven_checked)
inv_wrap :: proc() -> u32 {
    i: u32 = 1
    x: u32 = 4294967295
    for i > 0 {
        spec.invariant(x + 1 == 0)
        spec.decreases(i)
        spec.bound(2)
        i -= 1
    }
    return i
}
@(raven_checked)
post_measure_div0 :: proc() -> u32 {
    i: u32 = 1
    for i > 0 {
        spec.decreases(10 / i)
        spec.bound(2)
        i -= 1
    }
    return i
}

@(raven_checked)
cast_measure :: proc(a, b: u32) -> u32 {
    x := a
    for x < b {
        spec.decreases(u64(x - b))
        spec.bound(2)
        x += 1
    }
    return x
}

@(raven_checked)
helper :: proc(a: [1]u32) -> u32 { return a[0] + 1 }
@(raven_checked)
use_ns :: proc(EmitterOrder: u32, x_3: u32) -> u32 {
    arr := [1]u32{EmitterOrder}
    x := EmitterOrder
    {
        x := x_3
        return helper(arr) + x
    }
}

@(raven_checked)
collide_f3 :: proc(a: [1]u32, x_3: u32) -> u32 {
    x := a[0]
    {
        x := a[0]
        return x + x_3
    }
}

@(raven_checked)
instReprPair :: proc(x: u32) -> u32 {
    return x
}
