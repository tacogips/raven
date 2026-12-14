package adv_case

import "adv:show"

main :: proc() {
    base := Table{{{1, false}, {5, true}, {0, false}}, 0}
    if show.on("early_ok") {
        t := base
        r := early(&t, 0, 5)
        show.out("early_ok", "ret", r, "st", t)
    }
    if show.on("early_abort") {
        t := base
        r := early(&t, 1, 5)
        show.out("early_abort", "ret", r, "st", t)
    }
    if show.on("loop_break") {
        t := base
        r := loopb(&t, 10)
        show.out("loop_break", "ret", r, "st", t)
    }
    if show.on("loop_all") {
        t := base
        r := loopb(&t, 100)
        show.out("loop_all", "ret", r, "st", t)
    }
    if show.on("nested") {
        o := Org{{base, base}, 7}
        r := nested(&o, 1, 2)
        show.out("nested", "ret", r, "st", o)
    }
    if show.on("frozen") {
        show.out("frozen", "ret", frozen([4]u32{1, 2, 3, 4}, 1))
    }
    if show.on("shadow") {
        show.out("shadow", "ret", shadow(4))
    }
    if show.on("reborrow") {
        s := Slot{2, false}
        r := reborrow(&s, 3)
        show.out("reborrow", "ret", r, "st", s)
    }
    if show.on("call_sub") {
        t := base
        r := call_sub(&t, 1)
        show.out("call_sub", "ret", r, "st", t)
    }
    if show.on("call_sub_no") {
        t := base
        r := call_sub(&t, 2)
        show.out("call_sub_no", "ret", r, "st", t)
    }
    if show.on("guarded") {
        a := [4]u32{1, 2, 3, 4}
        r := guarded(&a, 0, 3)
        show.out("guarded", "ret", r, "a0", a)
    }
    if show.on("guarded_no") {
        a := [4]u32{1, 2, 3, 4}
        r := guarded(&a, 3, 3)
        show.out("guarded_no", "ret", r, "a0", a)
    }
    if show.on("count_down") {
        v: u32 = 6
        r := count_down(&v)
        show.out("count_down", "ret", r, "a0", v)
    }
    if show.on("halves") {
        a := [5]u32{1, 2, 3, 4, 5}
        halves(&a, 2)
        show.out("halves", "a0", a)
    }
    if show.on("halves_all") {
        a := [5]u32{1, 2, 3, 4, 5}
        halves(&a, 5)
        show.out("halves_all", "a0", a)
    }
    if show.on("trap_early") {
        t := base
        r := early(&t, show.dyn(u32(3)), 5)
        show.out("trap_early", "ret", r, "st", t)
    }
    if show.on("trap_guarded") {
        a := [4]u32{1, 2, 3, 4}
        r := guarded(&a, 1, show.dyn(u32(9)))
        show.out("trap_guarded", "ret", r, "a0", a)
    }
    if show.on("trap_halves") {
        a := [5]u32{1, 2, 3, 4, 5}
        halves(&a, show.dyn(u32(6)))
        show.out("trap_halves", "a0", a)
    }
}
