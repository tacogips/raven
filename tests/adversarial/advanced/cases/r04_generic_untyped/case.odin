package adv_case

first :: proc(x: $T) -> T {
    return x
}

plat :: proc() -> u8 {
    return u8(first(300))
}
