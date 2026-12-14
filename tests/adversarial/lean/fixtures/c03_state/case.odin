package fx

// Positive control: state updates. Nested update calls, results of update
// calls, early return after partial writes, copies of the state and of
// sub-structs, whole-state replacement, nested field paths, pure helpers that
// read the state by value.

Op :: enum u8 {
    Add,
    Sub,
    Neg  = 7,
    Halt = 200,
}

Pair :: struct {
    a: i16,
    b: i16,
}

Acc :: struct {
    v:    i32,
    n:    u8,
    last: Op,
    hist: Pair,
}

peek :: proc(a: Acc) -> i32 {
    return a.v + i32(a.n) + i32(a.hist.a)
}

swap :: proc(p: Pair) -> Pair {
    return Pair{a = p.b, b = p.a}
}

push :: proc(s: ^Acc, op: Op, x: i32) -> i32 {
    old := s.v
    s.last = op
    s.n += 1
    switch op {
    case .Add:
        s.v += x
    case .Sub:
        s.v -= x
    case .Neg:
        s.v = -s.v
    case .Halt:
        s.hist = Pair{a = i16(s.v), b = i16(x)}
        return old
    }
    s.hist.b = s.hist.a
    s.hist.a = i16(s.v)
    return s.v - old
}

twice :: proc(s: ^Acc, op: Op, x: i32) -> i32 {
    first := push(s, op, x)
    if first == 0 {
        return -1
    }
    second := push(s, op, first)
    snap := s^
    s.v = snap.v + second
    s.hist = swap(snap.hist)
    if snap.hist.a == s.hist.a {
        return peek(snap)
    }
    return peek(s^) - peek(snap)
}

reset :: proc(s: ^Acc, keep: bool) {
    if keep && s.n > 0 {
        return
    }
    s^ = Acc{last = .Halt, hist = Pair{b = 3}}
}

set_if :: proc(s: ^Acc, x: i32) {
    s.n = 99
    if x < 0 {
        return
    }
    s.v = x
    if x > 100 {
        reset(s, false)
        s.hist.a = 1
        return
    }
    s.hist.b = i16(x)
}

chain :: proc(s: ^Acc, x: i32) -> i32 {
    set_if(s, x)
    h := s.hist
    h.a += 1
    r := twice(s, .Sub, x)
    s.hist.b = h.a
    return push(s, .Add, r)
}
