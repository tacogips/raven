package adv_case

sum2 :: proc(xs, ys: []u32) -> u32 {
    xs[0] += 100
    return xs[0] + ys[0]
}

local_view :: proc(a: [4]u32) -> u32 {
    arr := a
    sub := arr[0:2]
    return sum2(sub, arr[0:2])
}
