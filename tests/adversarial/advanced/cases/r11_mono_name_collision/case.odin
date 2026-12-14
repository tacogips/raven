package adv_case

A__B :: struct {
    v: u8,
}

C :: struct {
    v: u8,
}

A :: struct {
    v: u64,
}

B__C :: struct {
    v: u8,
}

Pair :: struct($X, $Y: typeid) {
    x: X,
    y: Y,
}

P1 :: Pair(A__B, C)
P2 :: Pair(A, B__C)

bump2 :: proc(p: P2) -> u64 {
    q := p
    q.x.v += 1
    return q.x.v
}

bump1 :: proc(p: P1) -> u8 {
    return p.x.v
}
