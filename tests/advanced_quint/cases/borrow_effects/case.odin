package borrow_effects

import "raven:spec"

@(raven_checked)
mut_scoped :: proc(xs: []u32) {
    p := &xs[0]
    p^ = 42
}
@(raven_checked)
caller_p_s1a :: proc(arr: [2]u32) -> u32 {
    a := arr
    mut_scoped(a[:])
    return a[0]
}

Box :: struct { x: u32 }
@(raven_checked)
inc_box :: proc(s: ^Box) {
    s.x += 1
}
@(raven_checked)
mut_via_state :: proc(xs: []Box) {
    inc_box(&xs[0])
}
@(raven_checked)
caller_p_s1b :: proc(arr: [2]Box) -> u32 {
    a := arr
    mut_via_state(a[:])
    return a[0].x
}

Holder :: struct { arr: [2]u32 }
@(raven_checked)
bump :: proc(xs: []u32) {
    xs[0] = 77
}
@(raven_checked)
mut_nested :: proc(hs: []Holder) {
    bump(hs[0].arr[:])
}
@(raven_checked)
caller_p_s1c :: proc(arr: [2]Holder) -> u32 {
    a := arr
    mut_nested(a[:])
    return a[0].arr[0]
}

State :: struct { box: Holder, arr: [2]u32 }
@(raven_checked)
bump_ret :: proc(xs: []u32) -> u32 {
    xs[0] = 88
    return xs[0]
}
@(raven_checked)
update :: proc(s: ^State) -> u32 {
    p := &s.box
    return bump_ret(p.arr[:])
}

@(raven_checked)
big_div_wrap :: proc() -> u64 {
    a: u64 = 18446744073709551615
    i: u64 = 2
    for i > 0 {
        spec.decreases((a + a + i * 2) / 2)
        spec.bound(4)
        i -= 1
    }
    return i
}

@(raven_checked)
incr :: proc(xs: []u32) {
    xs[0] += 1
}
@(raven_checked)
loop_incr :: proc(s: ^State) {
    for i in u32(0) ..< u32(2) {
        incr(s.arr[:])
    }
}
