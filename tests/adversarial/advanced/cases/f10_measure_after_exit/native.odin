package adv_case

import "adv:show"

main :: proc() {
    if show.on("div") {
        show.out("div", "ret", meas_div(3))
    }
    if show.on("index") {
        xs := [3]u32{1, 2, 3}
        r := meas_index(xs[:])
        show.out("index", "ret", r, "a0", xs)
    }
    if show.on("c_plain") {
        show.out("c_plain", "ret", meas_plain(3))
    }
}
