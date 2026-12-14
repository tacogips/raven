package main

import "core:fmt"
import "core:os"
import p "raven:packages/09_borrowed_writeback"

show :: proc(tag: string, t: p.Table) {
    fmt.printf("%s", tag)
    for sl in t.slots {
        fmt.printf(" (%d,%v)", sl.hits, sl.active)
    }
    fmt.println()
}

main :: proc() {
    base := p.Table{slots = {{5, false}, {0, false}, {9, true}, {1, false}}}
    if len(os.args) > 1 {
        n := u32(len(os.args)) // 2
        t := base
        switch os.args[1] {
        case "fault:div_zero_mid_borrow":
            p.fault_mid_borrow(&t, 0, n - 2)
        case "fault:borrow_oob":
            _ = p.bump_or_abort(&t, n + 8, 5) // i = 10
        case:
            os.exit(64)
        }
        return
    }
    t := base
    fmt.println("bump(0,lim5)", p.bump_or_abort(&t, 0, 5))
    show("early_return", t)
    fmt.println("bump(1,lim5)", p.bump_or_abort(&t, 1, 5))
    show("normal", t)
    fmt.println("bump(2,lim10)", p.bump_or_abort(&t, 2, 10))
    show("exact_lim", t)

    o: p.Org
    p.nested_bump(&o, 1, 2)
    p.nested_bump(&o, 1, 2)
    p.nested_bump(&o, 0, 3)
    a, b := o.tables[1].slots[2], o.tables[0].slots[3]
    fmt.println("org total", o.total, "t1s2", a.hits, a.active, "t0s3", b.hits, b.active)

    pr := p.Pair{left = {2, false}, right = {10, false}}
    p.sibling_update(&pr)
    fmt.println("sibling", pr.left.hits, pr.left.active, pr.right.hits, pr.right.active)

    u := base
    p.fault_mid_borrow(&u, 3, 7)
    show("mid_ok", u)
}
