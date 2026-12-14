package adv_case

import "adv:show"

main :: proc() {
    if show.on("trap_div") {
        show.out("trap_div", "ret", inv_div(3, show.dyn(u32(0))))
    }
    if show.on("trap_index") {
        xs := [3]u32{1, 2, 3}
        r := inv_index(xs[:])
        show.out("trap_index", "ret", r, "a0", xs)
    }
    if show.on("c_div") {
        show.out("c_div", "ret", inv_div(3, 4))
    }
    if show.on("c_zero_trips") {
        show.out("c_zero_trips", "ret", inv_div(0, show.dyn(u32(0))))
    }
}
