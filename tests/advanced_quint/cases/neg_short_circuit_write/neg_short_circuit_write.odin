package neg_short_circuit_write

import "raven:spec"

// Valid Odin that the Quint extraction must refuse: a call that writes through a
// slice argument where it is only conditionally evaluated (right operand of &&)
// or evaluated again on every test (loop condition). The write-back cannot be
// modelled soundly there, so the extractor says so instead of guessing.

@(raven_checked)
poke :: proc(xs: []u32) -> bool {
    if u32(len(xs)) == 0 {
        return false
    }
    xs[0] += 1
    return true
}

@(raven_checked)
conditional_write :: proc(a: [4]u32, c: bool) -> bool {
    arr := a
    return c && poke(arr[:])
}

@(raven_checked)
write_in_condition :: proc(a: [4]u32) -> u32 {
    arr := a
    n: u32 = 0
    for poke(arr[:]) {
        spec.bound(3)
        n += 1
        if n > 2 {
            break
        }
    }
    return n
}
