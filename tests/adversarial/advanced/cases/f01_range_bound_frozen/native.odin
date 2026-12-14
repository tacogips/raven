package adv_case

import "adv:show"

main :: proc() {
    if show.on("grow") {
        show.out("grow", "ret", range_grow(2))
    }
    if show.on("shrink") {
        show.out("shrink", "ret", range_shrink(6))
    }
    if show.on("elem") {
        xs := [2]u32{4, 0}
        r := range_elem(xs[:])
        show.out("elem", "ret", r, "a0", xs)
    }
    if show.on("c_plain") {
        show.out("c_plain", "ret", range_plain(5))
    }
    if show.on("c_empty") {
        show.out("c_empty", "ret", range_plain(0))
    }
}
