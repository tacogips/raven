package corpus

Holder :: struct {
    view: []u8,
    rows: [2][]u8,
}

give :: proc(xs: []u8) -> []u8 {
    return xs
}

local_views :: proc(xs: []u8, a: [4]u8) -> u8 {
    s: []u8
    t := xs[1:]
    u: []u8 = xs
    return 0
}

reassign :: proc(xs: []u8) {
    xs = xs[1:]
}

temp_view :: proc() -> u8 {
    return take(make_arr()[:])
}

make_arr :: proc() -> [3]u8 {
    return [3]u8{1, 2, 3}
}

take :: proc(xs: []u8) -> u8 {
    return 0
}

// expect: E_SLICE_FIELD 4:11
// expect: E_SLICE_FIELD 5:14
// odin-check: fails
// expect: E_SLICE_ESCAPE 8:27
// expect: E_BORROW_UNINIT 13:5
// expect: E_SLICE 14:5
// expect: E_SLICE 15:5
// expect: E_SLICE 20:5
// expect: E_SLICE_ESCAPE 24:17
