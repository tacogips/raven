package adv_case

import "adv:show"

main :: proc() {
    base := T{{1, 2, 3, 4}, {{5, 6}, 7}, {{1, 2}, {3, 4}}}
    if show.on("whole") {
        s := base
        r := whole(&s)
        show.out("whole", "ret", r, "st", s)
    }
    if show.on("in_expr") {
        s := base
        r := in_expr(&s)
        show.out("in_expr", "ret", r, "st", s)
    }
    if show.on("via_field") {
        s := base
        via_field(&s)
        show.out("via_field", "st", s)
    }
    if show.on("via_row") {
        s := base
        via_row(&s)
        show.out("via_row", "st", s)
    }
    if show.on("c_assigned") {
        s := base
        also_assigned(&s)
        show.out("c_assigned", "st", s)
    }
    if show.on("c_param") {
        a := [4]u32{1, 2, 3, 4}
        param(&a)
        show.out("c_param", "a0", a)
    }
}
