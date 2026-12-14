package adv_case

// F5: a scoped borrow `p := &place` is a copy that is written back only when the borrow pass saw an assignment to
// it (Borrow_Info.writes). A write through a slice of the borrowed array is a Call_Stmt / Call, which the pass does
// not count, so the write never reaches the place.

Inner :: struct {
    arr: [2]u32,
    n:   u32,
}

T :: struct {
    arr:   [4]u32,
    inner: Inner,
    rows:  [2][2]u32,
}

fill :: proc(xs: []u32, v: u32) {
    xs[0] = v
}

bump :: proc(xs: []u32) -> u32 {
    xs[1] += 1
    return xs[1]
}

whole :: proc(s: ^T) -> u32 {
    p := &s.arr
    fill(p^[:], 9)
    return s.arr[0]
}

in_expr :: proc(s: ^T) -> u32 {
    p := &s.arr
    r := bump(p^[:])
    return r
}

via_field :: proc(s: ^T) {
    p := &s.inner
    fill(p.arr[:], 9)
}

via_row :: proc(s: ^T) {
    p := &s.rows[1]
    fill(p^[:], 9)
}

// control: an assignment through the borrow next to the slice write
also_assigned :: proc(s: ^T) {
    p := &s.arr
    fill(p^[:], 9)
    p[3] = 1
}

// control: a pointer parameter is always written back
param :: proc(a: ^[4]u32) {
    fill(a^[:], 9)
}
