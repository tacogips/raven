package adv_case

import "adv:show"

main :: proc() {
    if show.on("slice") {
        xs := [4]u32{1, 5, 6, 7}
        add_bump(xs[:])
        show.out("slice", "a0", xs)
    }
    if show.on("state") {
        s := T{{10, 5, 6, 7}, 0}
        sub_state(&s)
        show.out("state", "st", s)
    }
    if show.on("c_other") {
        xs := [4]u32{1, 5, 6, 7}
        add_other(xs[:])
        show.out("c_other", "a0", xs)
    }
    if show.on("c_explicit") {
        xs := [4]u32{1, 5, 6, 7}
        add_explicit(xs[:])
        show.out("c_explicit", "a0", xs)
    }
}
