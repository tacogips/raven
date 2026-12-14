package adv_case

import "adv:show"

main :: proc() {
    if show.on("use4") {
        b := B4{{7, 0, 0, 0}, 1}
        r := use4(&b, 3)
        show.out("use4", "ret", r, "st", b)
    }
    if show.on("use4_full") {
        b := B4{{7, 8, 9, 10}, 4}
        r := use4(&b, 3)
        show.out("use4_full", "ret", r, "st", b)
    }
    if show.on("use2") {
        b := B2{{100, 0}, 1}
        r := use2(&b, 27)
        show.out("use2", "ret", r, "st", b)
    }
    if show.on("picks") {
        show.out("picks", "ret", picks(1, 9))
    }
    if show.on("picks2") {
        show.out("picks2", "ret", picks(252, -9))
    }
    if show.on("gcd") {
        show.out("gcd", "ret", gcd(1071, 462))
    }
    if show.on("gcd0") {
        show.out("gcd0", "ret", gcd(0, 0))
    }
    if show.on("even") {
        show.out("even", "ret", is_even(37))
    }
    if show.on("odd") {
        show.out("odd", "ret", is_odd(37))
    }
}
