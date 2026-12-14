package main

import "core:fmt"
import "core:os"
import p "raven:packages/08_borrows_disjoint"

show :: proc(tag: string, s: p.Pair_Arr) {
    fmt.printfln("%s arr=%v a=%d b=%d checksum=%d", tag, s.arr, s.a, s.b, p.checksum(s))
}

main :: proc() {
    base := p.Pair_Arr{arr = {10, 20, 30, 40}, a = 1, b = 2}
    if len(os.args) > 1 {
        n := u32(len(os.args)) // 2
        s := base
        switch os.args[1] {
        case "fault:swap_oob":
            _ = p.swap_guarded(&s, n + 97, 0) // i = 99
        case "fault:mid_gt_len":
            p.add_halves(&s, n + 3) // mid = 5 > 4
        case:
            os.exit(64)
        }
        return
    }
    s := base
    show("init", s)
    p.swap_fields(&s)
    show("swap_fields", s)
    fmt.println("swap_guarded(0,3)", p.swap_guarded(&s, 0, 3))
    show("after", s)
    fmt.println("swap_guarded(2,2)", p.swap_guarded(&s, 2, 2))
    show("noop", s)
    t := base
    p.add_halves(&t, 2)
    show("add_halves2", t)
    t = base
    p.add_halves(&t, 0)
    show("add_halves0", t)
    t = base
    p.add_halves(&t, 4)
    show("add_halves4", t)
    t = base
    p.add_halves(&t, 1)
    show("add_halves1", t)
    x, y: u32 = 7, 9
    p.swap_u32(&x, &y)
    fmt.println("swap_u32", x, y)
    p.swap_u32(&x, &y)
    fmt.println("swap_u32 twice", x, y)
}
