package adv_case

import "adv:show"

main :: proc() {
    if show.on("neq") {
        a := [4]u32{1, 2, 3, 4}
        stale(&a, 0, 2)
        show.out("neq", "a0", a)
    }
    if show.on("lt") {
        a := [4]u32{1, 2, 3, 4}
        stale_lt(&a, 0, 2)
        show.out("lt", "a0", a)
    }
    if show.on("c_fresh") {
        a := [4]u32{1, 2, 3, 4}
        fresh(&a, 0, 2)
        show.out("c_fresh", "a0", a)
    }
    if show.on("c_same") {
        a := [4]u32{1, 2, 3, 4}
        fresh(&a, 2, 2)
        show.out("c_same", "a0", a)
    }
}
