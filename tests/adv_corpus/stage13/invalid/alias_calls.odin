package corpus

S :: struct {
    a:   u32,
    b:   u32,
    arr: [4]u32,
}

swap :: proc(a, b: ^u32) {
    a^, b^ = b^, a^
}

pair :: proc(x: u32, p: ^S, q: ^u32) {
    q^ += p.a + x
}

fill :: proc(xs, ys: []u32) {
    xs[0] = ys[0]
}

peek :: proc(q: ^u32, #by_ptr c: S) {
    q^ += c.a
}

same_local :: proc() {
    x: u32 = 1
    swap(&x, &x)
}

parent_child_local :: proc() {
    l: S
    pair(1, &l, &l.a)
}

parent_child_state :: proc(s: ^S) {
    pair(1, s, &s.a)
}

same_const_index :: proc(s: ^S) {
    swap(&s.arr[1], &s.arr[1])
}

unguarded_index :: proc(s: ^S, i, j: u32) {
    swap(&s.arr[i], &s.arr[j])
}

stale_guard :: proc(s: ^S, i, j: u32) {
    k := j
    if i != k {
        k = i
        swap(&s.arr[i], &s.arr[k])
    }
}

mutable_and_shared :: proc(s: ^S) {
    peek(&s.a, s^)
}

overlapping_slices :: proc(s: ^S) {
    fill(s.arr[:3], s.arr[2:])
}

whole_and_part :: proc(xs: []u32) {
    fill(xs, xs[1:])
}

unproved_split :: proc(s: ^S, i, j: u32) {
    fill(s.arr[:i], s.arr[j:])
}

same_pointer :: proc(p: ^u32) {
    swap(p, p)
}

// expect: E_ALIAS_OVERLAP 27:5
// expect: E_ALIAS_OVERLAP 32:5
// expect: E_ALIAS_OVERLAP 36:5
// expect: E_ALIAS_OVERLAP 40:5
// expect: E_ALIAS_OVERLAP 44:5
// expect: E_ALIAS_OVERLAP 51:9
// expect: E_ALIAS_OVERLAP 56:5
// expect: E_ALIAS_OVERLAP 60:5
// expect: E_ALIAS_OVERLAP 64:5
// expect: E_ALIAS_OVERLAP 68:5
// expect: E_ALIAS_OVERLAP 72:5
