package fx

// Positive control: explicit state passing, nested update calls, value copies
// of the state and of sub-structs, whole-state replacement, early return.
Pair :: struct {
    lo: u8,
    hi: u8,
}

St :: struct {
    p:     Pair,
    total: u32,
    on:    bool,
}

sum :: proc(p: Pair) -> u32 {
    return u32(p.lo) + u32(p.hi)
}

add :: proc(s: ^St, d: u8) -> u32 {
    s.p.lo += d
    s.total += u32(d)
    return s.total
}

twice :: proc(s: ^St, d: u8) -> u32 {
    x := add(s, d)
    x = add(s, u8(x))
    return x + s.total
}

snap :: proc(s: ^St) -> u8 {
    old := s^
    inner := s.p
    inner.lo = 99
    add(s, 1)
    s.p.hi = old.p.lo + inner.lo
    if s.on {
        s^ = St{p = old.p, total = 7}
        return s.p.lo
    }
    s.on = !old.on
    return inner.lo
}

early :: proc(s: ^St, d: u8) {
    if d == 0 {
        return
    }
    s.total = sum(s.p)
    s.p = Pair{hi = d}
}

tail :: proc(s: ^St, d: u8) -> u32 {
    if d > 3 {
        return add(s, d)
    } else {
        return twice(s, d)
    }
}

swap :: proc(s: ^St) {
    s.p = Pair{lo = s.p.hi, hi = s.p.lo}
}
