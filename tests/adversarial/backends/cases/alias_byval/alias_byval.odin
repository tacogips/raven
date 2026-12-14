package alias_byval

// Odin passes a large struct "by value" as a hidden pointer to the caller's
// storage. When the same object is also passed as `^T`, the callee can observe
// its own writes through the by-value parameter. A copy-in model would not.

Big :: struct {
    a: [8]u64,
    n: u64,
}

poke :: proc(s: ^Big, old: Big) -> u64 {
    s.n = 99
    s.a[0] = 77
    return old.n + old.a[0]
}

run_poke :: proc(s: ^Big) -> u64 {
    return poke(s, s^)
}

fill :: proc(xs: []u64, src: [8]u64) -> u64 {
    xs[0] = 1000
    xs[7] = 2000
    return src[0] + src[7]
}

run_fill :: proc(s: ^Big) -> u64 {
    return fill(s.a[:], s.a)
}
