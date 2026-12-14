package adv_case

fill :: proc(xs: []u32, v: u32) {
    xs[0] = v
}

f :: proc(a: [4]u32) -> u32 {
    arr := a
    p := &arr[0]
    fill(arr[:], 9)
    return p^
}
