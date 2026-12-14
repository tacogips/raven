package adv_case

import "adv:show"

main :: proc() {
    if show.on("trap_add") {
        show.out("trap_add", "ret", inv_add(255))
    }
    if show.on("sub") {
        show.out("sub", "ret", inv_sub(1, 2))
    }
    if show.on("c_add") {
        show.out("c_add", "ret", inv_add(7))
    }
    if show.on("trap_c_sub") {
        show.out("trap_c_sub", "ret", inv_sub(2, 2))
    }
}
