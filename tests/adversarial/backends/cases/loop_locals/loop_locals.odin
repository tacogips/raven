package loop_locals

import "raven:spec"

// A local declared in a loop body is a new zeroed variable in every iteration,
// and a declaration in an inner scope hides, but does not change, the outer one.

fresh_local :: proc(xs: [4]u32) -> u32 {
    total: u32 = 0
    for i in u32(0) ..< 4 {
        acc: u32
        acc += xs[i]
        total += acc
    }
    return total
}

fresh_array :: proc(n: u32) -> u32 {
    total: u32 = 0
    for i in u32(0) ..< 3 {
        buf: [2]u32
        buf[0] += i + n
        total += buf[0] + buf[1]
        buf[1] = 7
    }
    return total
}

shadow :: proc(x: u32) -> u32 {
    y := x
    {
        y := y + 1
        y += 10
    }
    if x > 2 {
        y := u32(100)
        y += 1
    }
    return y
}

shadow_loop :: proc(n: u32) -> u32 {
    i: u32 = 7
    c: u32 = 0
    for i in u32(0) ..< 3 {
        c += i + n
    }
    return c * 100 + i
}

while_fresh :: proc(n: u32) -> u32 {
    total: u32 = 0
    k := n
    for k > 0 {
        spec.decreases(k)
        spec.bound(8)
        seen: bool
        if !seen {
            total += 1
        }
        seen = true
        k -= 1
    }
    return total
}
