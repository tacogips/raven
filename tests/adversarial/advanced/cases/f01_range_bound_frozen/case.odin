package adv_case

// F1: Odin evaluates the upper bound of `for i in lo ..< hi` before every iteration. The frontend freezes it in a
// temporary (`_hi`) once, before the loop.

range_grow :: proc(n0: u32) -> u32 {
    n := n0
    c: u32 = 0
    for i in u32(0) ..< n {
        if n < 6 {
            n += 1
        }
        c += 1
    }
    return c
}

range_shrink :: proc(n0: u32) -> u32 {
    n := n0
    c: u32 = 0
    for i in u32(0) ..< n {
        n -= 1
        c += 1
    }
    return c
}

range_elem :: proc(xs: []u32) -> u32 {
    c: u32 = 0
    for i in u32(0) ..< xs[0] {
        if xs[0] > 0 {
            xs[0] -= 1
        }
        c += 1
    }
    return c
}

// control: the body does not touch the bound
range_plain :: proc(n: u32) -> u32 {
    c: u32 = 0
    for i in u32(1) ..< n {
        c += i
    }
    return c
}
