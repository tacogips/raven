package adv_case

import "adv:show"

main :: proc() {
    if show.on("update") {
        s := T{1}
        r := update_dest(&s)
        show.out("update", "ret", r, "st", s)
    }
    if show.on("borrow") {
        show.out("borrow", "ret", borrow_dest())
    }
    if show.on("after") {
        s := T{1}
        r := after_borrow(&s)
        show.out("after", "ret", r, "st", s)
    }
    if show.on("c_read_first") {
        s := T{1}
        r := read_first(&s)
        show.out("c_read_first", "ret", r, "st", s)
    }
}
