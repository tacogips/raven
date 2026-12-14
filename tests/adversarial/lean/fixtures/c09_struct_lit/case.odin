package fx

// Positive control. Struct literals: empty, partial, positional, nested, and with an enum field
// whose zero value is a named member.

Kind :: enum u8 {
    None_Yet,
    Ready,
}

In :: struct {
    a: i16,
    b: bool,
}

Out :: struct {
    x:  i32,
    k:  Kind,
    in_: In,
    y:  u8,
}

empty :: proc() -> Out {
    return Out{}
}

partial_lit :: proc(v: i32) -> Out {
    return Out{x = v, in_ = In{b = true}}
}

positional :: proc(v: i16) -> In {
    return In{v, v > 3}
}

nested :: proc(v: i32) -> i32 {
    o := Out{y = 7, in_ = In{a = i16(v)}}
    o.in_.a += 1
    p := o
    p.in_ = In{}
    return o.x + i32(o.in_.a) + i32(o.y) + i32(p.in_.a)
}

same :: proc(a, b: In) -> bool {
    return a.a == b.a && a.b == b.b || a.b != b.b
}
