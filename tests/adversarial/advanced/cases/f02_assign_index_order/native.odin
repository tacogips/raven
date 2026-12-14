package adv_case

import "adv:show"

main :: proc() {
    if show.on("slice") {
        xs := [4]u32{1, 5, 6, 7}
        store_at(xs[:])
        show.out("slice", "a0", xs)
    }
    if show.on("state") {
        s := T{{1, 5, 6, 7}}
        store_state(&s)
        show.out("state", "st", s)
    }
    if show.on("c_fixed") {
        xs := [4]u32{1, 5, 6, 7}
        store_fixed(xs[:])
        show.out("c_fixed", "a0", xs)
    }
    if show.on("c_par") {
        xs := [4]u32{1, 5, 6, 7}
        store_par(xs[:])
        show.out("c_par", "a0", xs)
    }
}
