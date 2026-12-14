package adv_case

T :: struct {
    arr: [4]u32,
    k:   u32,
}

next :: proc(s: ^T) -> u32 {
    s.k += 1
    return 7
}

store :: proc(s: ^T) {
    s.arr[s.k] = next(s)
}
