package adv_case

// F2: Odin computes the address of the assignment target before it evaluates the right-hand side. The evaluator
// evaluates the value first and the index expressions of the target afterwards.

T :: struct {
    arr: [4]u32,
}

// writes through its slice and returns the old first element
bump :: proc(xs: []u32) -> u32 {
    old := xs[0]
    xs[0] = old + 1
    return old
}

store_at :: proc(xs: []u32) {
    xs[xs[0]] = bump(xs)
}

store_state :: proc(s: ^T) {
    s.arr[s.arr[0]] = bump(s.arr[:])
}

// control: the index does not read what the call writes
store_fixed :: proc(xs: []u32) {
    xs[2] = bump(xs)
}

// control: a parallel assignment freezes its targets first (lower_tuple_assign)
store_par :: proc(xs: []u32) {
    xs[xs[0]], xs[3] = bump(xs), 9
}
