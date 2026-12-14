package main

import "core:fmt"
import p "raven:packages/04_loop_while_decreases"

main :: proc() {
    a := [8]u32{1, 3, 5, 7, 9, 11, 13, 15}
    for t in ([?]u32{1, 3, 5, 7, 9, 11, 13, 15, 0, 4, 16}) {
        fmt.println("bsearch", t, p.bsearch_u32(a, t))
    }
    // Target at the first midpoint (index 4): found in one trip, within bound 2.
    fmt.println("tight hit", p.bsearch_tight_bound(a, 9))
    // Target at index 2: 2 trips (mid 4 -> mid 2); still within bound 2.
    fmt.println("tight hit2", p.bsearch_tight_bound(a, 5))
    for s in ([?]u32{1, 2, 3, 7, 8, 100, max(u32)}) {
        fmt.println("strided_sum", s, p.strided_sum(a, s))
    }
}
