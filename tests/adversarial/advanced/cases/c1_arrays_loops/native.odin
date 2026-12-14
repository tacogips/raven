package adv_case

import "adv:show"

main :: proc() {
    if show.on("grid") {
        g: Grid
        g.cells[1][2].v = 5
        grid_set(&g, 1, 2, -7)
        show.out("grid", "st", g)
    }
    if show.on("copy") {
        show.out("copy", "ret", copy_sem([4]u32{1, 2, 3, 4}))
    }
    if show.on("par") {
        show.out("par", "ret", par([4]u32{1, 2, 3, 4}, 1))
    }
    if show.on("hoist") {
        show.out("hoist", "ret", hoist([4]u32{1, 2, 3, 4}))
    }
    if show.on("count") {
        xs := [6]u32{3, 0, 4, 9, 1, 1}
        r := count_loop(xs[:], 5)
        show.out("count", "ret", r, "a0", xs)
    }
    if show.on("count_all") {
        xs := [3]u32{3, 0, 4}
        r := count_loop(xs[:], 5)
        show.out("count_all", "ret", r, "a0", xs)
    }
    if show.on("nested") {
        show.out("nested", "ret", nested([3]u8{3, 0, 7}))
    }
    if show.on("sw") {
        show.out("sw", "ret", sw([3]Color{.Green, .Red, .Blue}))
    }
    if show.on("first_gt") {
        xs := [4]u32{1, 5, 9, 2}
        r := first_gt(xs[:], 4)
        show.out("first_gt", "ret", r, "a0", xs)
    }
    if show.on("first_none") {
        xs := [4]u32{1, 5, 9, 2}
        r := first_gt(xs[:], 40)
        show.out("first_none", "ret", r, "a0", xs)
    }
    if show.on("win") {
        show.out("win", "ret", win([6]u32{9, 8, 7, 6, 5, 4}, 1, 4))
    }
    if show.on("get") {
        show.out("get", "ret", get([4]u32{1, 2, 3, 4}, 3))
    }
    if show.on("wrap_range") {
        show.out("wrap_range", "ret", wrap_range(250))
    }
    if show.on("trap_neg") {
        show.out("trap_neg", "ret", get([4]u32{1, 2, 3, 4}, show.dyn(i8(-1))))
    }
    if show.on("trap_high") {
        show.out("trap_high", "ret", get([4]u32{1, 2, 3, 4}, show.dyn(i8(4))))
    }
    if show.on("trap_slice") {
        show.out("trap_slice", "ret", win([6]u32{9, 8, 7, 6, 5, 4}, show.dyn(u32(4)), 2))
    }
    if show.on("trap_slice_high") {
        show.out("trap_slice_high", "ret", win([6]u32{9, 8, 7, 6, 5, 4}, 1, show.dyn(u32(7))))
    }
}
