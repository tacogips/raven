package adv_case

import "adv:show"

main :: proc() {
    if show.on("swapped") {
        xs := [2]u32{1, 5}
        r := lit_swapped(xs[:])
        show.out("swapped", "ret", r, "a0", xs)
    }
    if show.on("local") {
        xs := [2]u32{1, 5}
        r := lit_local(xs[:])
        show.out("local", "ret", r, "a0", xs)
    }
    if show.on("c_decl") {
        xs := [2]u32{1, 5}
        r := lit_decl(xs[:])
        show.out("c_decl", "ret", r, "a0", xs)
    }
    if show.on("c_pos") {
        xs := [2]u32{1, 5}
        r := lit_pos(xs[:])
        show.out("c_pos", "ret", r, "a0", xs)
    }
}
