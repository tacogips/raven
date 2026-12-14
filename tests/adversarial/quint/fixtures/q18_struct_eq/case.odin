package fx

// Bool comparisons, struct literals (positional, partial, empty),
// struct-valued locals and whole sub-struct assignment. (Struct comparison is
// rejected by the frontend with E_TYPE_MISMATCH.)
P :: struct {
    a: i16,
    b: bool,
}

W :: struct {
    p: P,
    o: P,
    n: u8,
}

same :: proc(x, y: P) -> bool {
    return x.a == y.a && x.b == y.b
}

differ :: proc(x, y: W) -> bool {
    return x.n != y.n || same(x.p, y.o) != same(x.o, y.p)
}

bools :: proc(a, b: bool) -> bool {
    return (a == b) != (!a || b)
}

build :: proc(a: i16, b: bool) -> W {
    w: W
    w.p = P{a, b}
    e := P{}
    if same(w.p, e) {
        w.n = 1
    }
    w.o = P{b = !b}
    w.o.a = w.p.a + 1
    t := w
    t.p.a = 99
    if same(t.p, w.p) {
        w.n += 10
    }
    return w
}
