package slice_reread

import "raven:spec"

// A mutable parameter is read again after the procedure wrote through it.

Ctr :: struct {
    n:   u32,
    log: [4]u32,
}

inc :: proc(xs: []u32) -> u32 {
    xs[0] += 1
    return xs[0]
}

prefix_sum :: proc(xs: []u32) {
    n := u32(len(xs))
    i: u32 = 1
    for i < n {
        spec.decreases(n - i)
        spec.bound(8)
        xs[i] += xs[i - 1]
        i += 1
    }
}

struct_slice :: proc(xs: []Ctr) -> u32 {
    xs[0].n = 5
    xs[0].log[2] = xs[0].n + 1
    return xs[0].n + xs[0].log[2]
}

sub_reread :: proc(xs: []u32) -> u32 {
    xs[1] = 70
    return inc(xs[1:])
}

len_reread :: proc(xs: []u32) -> u32 {
    xs[0] = 9
    return u32(len(xs)) * 100 + xs[0]
}

ptr_reread :: proc(k: u32, c: ^Ctr) -> u32 {
    c.n += k
    c.log[1] = c.n
    return c.n + c.log[1]
}

two_ptr :: proc(a, b: ^u32) -> u32 {
    a^ += 1
    b^ += a^
    return a^ + b^
}

state_and_ptr :: proc(c: ^Ctr, x: ^u32) -> u32 {
    c.n += 2
    x^ += c.n
    return x^ + c.n
}
