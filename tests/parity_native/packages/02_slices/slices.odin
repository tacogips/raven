package slices

import "raven:spec"

// Stage 10/11 positive corpus: borrowed slice views, subslicing of a field
// array, explicit u32(len(xs)) conversions and slice write-back.

Buf :: struct {
    data: [6]u32,
}

@(raven_checked)
slice_sum :: proc(xs: []u32) -> u32 {
    n := u32(len(xs))
    acc: u32 = 0
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        acc += xs[i]
        i += 1
    }
    return acc
}

@(raven_checked)
slice_clamp_mut :: proc(xs: []u32, cap: u32) {
    n := u32(len(xs))
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        if xs[i] > cap {
            xs[i] = cap
        }
        i += 1
    }
}

@(raven_checked)
clamp_window :: proc(b: ^Buf, lo, hi, cap: u32) {
    slice_clamp_mut(b.data[lo:hi], cap)
}

@(raven_checked)
window_sum :: proc(#by_ptr b: Buf, lo, hi: u32) -> u32 {
    data := b.data
    return slice_sum(data[lo:hi])
}
