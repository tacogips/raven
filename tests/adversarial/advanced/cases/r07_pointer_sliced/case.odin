package adv_case

T :: struct {
    arr: [4]u32,
}

fill :: proc(xs: []u32, v: u32) {
    xs[0] = v
}

f :: proc(s: ^T) {
    p := &s.arr
    fill(p[:], 9)
}
