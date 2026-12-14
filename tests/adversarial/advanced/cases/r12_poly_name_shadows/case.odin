package adv_case

Elem :: u8

wide :: proc(x: $Elem) -> Elem {
    y: Elem = x
    return y + 1
}

f :: proc(v: u32) -> u32 {
    return wide(v)
}
