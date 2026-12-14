package adv_case

import "adv:show"

main :: proc() {
    if show.on("small") {
        show.out("small", "ret", small(5))
    }
    if show.on("small_elem") {
        show.out("small_elem", "ret", small_elem(5))
    }
    if show.on("c_big") {
        show.out("c_big", "ret", big(5))
    }
    if show.on("c_copy") {
        show.out("c_copy", "ret", small_copy(5))
    }
}
