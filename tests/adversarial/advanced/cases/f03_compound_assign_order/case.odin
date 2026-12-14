package adv_case

// F3: for `place op= rhs` Odin evaluates rhs first and loads the old value of the place afterwards. The frontend
// lowers it to `place = place op rhs` and the evaluator reads the left operand first.

T :: struct {
    arr: [4]u32,
    n:   u32,
}

bump :: proc(xs: []u32) -> u32 {
    old := xs[0]
    xs[0] = old + 1
    return old
}

add_bump :: proc(xs: []u32) {
    xs[0] += bump(xs)
}

sub_state :: proc(s: ^T) {
    s.arr[0] -= bump(s.arr[:])
}

// control: the place is not written by the call
add_other :: proc(xs: []u32) {
    xs[1] += bump(xs)
}

// control: the explicit form reads the left operand first in Odin as well
add_explicit :: proc(xs: []u32) {
    xs[0] = xs[0] + bump(xs)
}
