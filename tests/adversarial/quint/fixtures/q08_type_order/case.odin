package fx

// Types used before their declaration, a procedure without parameters, a
// struct with one field, and a callee declared after its caller.
Outer :: struct {
    inner: Inner,
    kind:  Kind,
}

Inner :: struct {
    only: i16,
}

Kind :: enum i8 {
    Neg = -1,
    Zero,
    Pos,
}

make_outer :: proc() -> Outer {
    return Outer{inner = later(4), kind = .Pos}
}

sign :: proc(o: Outer) -> i8 {
    return i8(o.kind) * i8(o.inner.only)
}

later :: proc(v: i16) -> Inner {
    return Inner{only = v + SEVEN}
}

SEVEN :: 7
