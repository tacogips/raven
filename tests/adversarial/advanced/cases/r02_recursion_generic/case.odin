package adv_case

gdown :: proc(x: $T) -> T {
    if x == 0 {
        return 0
    }
    return gdown(x - 1)
}

use :: proc(v: u32) -> u32 {
    return gdown(v)
}
