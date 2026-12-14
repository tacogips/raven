package corpus

swap_first :: proc(xs: []u8, ys: []u8) {
    t := xs[0]
    xs[0] = ys[0]
    ys[0] = t
}

copy_prefix :: proc(dst: []u8, src: []u8) {
    dst[0] = src[0]
}

forward :: proc(xs: []u8) {
    xs[0] = 1
}

overlap :: proc(buf: [6]u8) -> u8 {
    b := buf
    swap_first(b[0:3], b[2:5])
    copy_prefix(b[:], b[1:])
    return b[0]
}

through_alias :: proc(xs: []u8) {
    copy_prefix(xs, xs[1:])
}

read_only_ok :: proc(xs: []u8, ys: []u8) -> u8 {
    return xs[0] + ys[0]
}

fine :: proc(buf: [6]u8) -> u8 {
    b := buf
    forward(b[1:])
    return read_only_ok(b[0:2], b[1:3])
}

// expect: E_ALIAS_OVERLAP 19:5
// expect: E_ALIAS_OVERLAP 20:5
// expect: E_ALIAS_OVERLAP 25:5
