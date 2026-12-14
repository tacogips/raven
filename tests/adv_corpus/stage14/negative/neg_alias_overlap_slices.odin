package neg

S :: struct {
    arr: [4]u32,
}

fill :: proc(xs, ys: []u32) {
    xs[0] = ys[0]
}

f :: proc(s: ^S) {
    fill(s.arr[:3], s.arr[2:])
}

// expect: E_ALIAS_OVERLAP 12:5
