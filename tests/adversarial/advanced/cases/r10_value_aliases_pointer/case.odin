package adv_case

Big :: struct {
    a: [8]u64,
}

g :: proc(p: ^Big, old: Big) -> u64 {
    p.a[0] += 100
    return old.a[0]
}

f :: proc(v: u64) -> u64 {
    x: Big
    x.a[0] = v
    r := g(&x, x)
    return r
}
