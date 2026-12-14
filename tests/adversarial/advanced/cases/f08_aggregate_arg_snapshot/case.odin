package adv_case

// F8: the evaluator copies call arguments only when the callee starts (exec_proc). An aggregate argument that a
// later argument of the same call changes through a slice is therefore seen changed. Odin loads a small struct
// when it evaluates the argument, so the callee sees the old value. (A large aggregate is passed by reference by
// the Odin ABI and happens to agree on darwin arm64: label c_big. The call-site alias check does not look into
// nested calls, so neither form is rejected.)

Small :: struct {
    a: [2]u8,
}

Big :: struct {
    a: [8]u64,
}

bump8 :: proc(xs: []u8) -> u8 {
    xs[0] += 1
    return 0
}

first_small :: proc(s: Small, pad: u8) -> u8 {
    return s.a[0]
}

small :: proc(v: u8) -> u8 {
    s: Small
    s.a[0] = v
    return first_small(s, bump8(s.a[:]))
}

small_elem :: proc(v: u8) -> u8 {
    ss: [2]Small
    ss[1].a[0] = v
    return first_small(ss[1], bump8(ss[1].a[:]))
}

bump64 :: proc(xs: []u64) -> u64 {
    xs[0] += 1
    return 0
}

first_big :: proc(b: Big, pad: u64) -> u64 {
    return b.a[0]
}

big :: proc(v: u64) -> u64 {
    b: Big
    b.a[0] = v
    return first_big(b, bump64(b.a[:]))
}

// control: the copy is explicit
small_copy :: proc(v: u8) -> u8 {
    s: Small
    s.a[0] = v
    t := s
    return first_small(t, bump8(s.a[:]))
}
