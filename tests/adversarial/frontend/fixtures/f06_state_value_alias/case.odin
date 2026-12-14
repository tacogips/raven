package fx

Big :: struct {
    a: i64,
    b: i64,
    c: i64,
    d: i64,
    e: i64,
    f: i64,
}

// `old` is the current state passed by value. Odin passes a struct this large
// by reference, so natively `old` aliases `s^` and observes the writes below.
// The IR copies `old` at the call.
apply :: proc(s: ^Big, old: Big) -> i64 {
    s.a += 100
    s.b += old.a
    return old.a
}

outer :: proc(s: ^Big) -> i64 {
    r := apply(s, s^)
    return r
}

inner_set :: proc(s: ^Big, v: Big) {
    s.a = v.a + 1
    s.b = v.a + 1
}

outer_set :: proc(s: ^Big) {
    inner_set(s, s^)
}

// Positive controls: the same data flow without an aliased value argument.
flip :: proc(o: Big) -> Big {
    return Big{a = o.f, b = o.e, c = o.d, d = o.c, e = o.b, f = o.a}
}

flip_state :: proc(s: ^Big) {
    s^ = flip(s^)
}

rot :: proc(s: ^Big) {
    s^ = Big{a = s.b, b = s.c, c = s.d, d = s.e, e = s.f, f = s.a}
}

outer_copy :: proc(s: ^Big) -> i64 {
    snapshot := s^
    r := apply(s, snapshot)
    return r
}
