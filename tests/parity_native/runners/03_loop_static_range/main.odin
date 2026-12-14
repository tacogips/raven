package main

import "core:fmt"
import p "raven:packages/03_loop_static_range"

main :: proc() {
    a := [8]u32{3, 0, 9, 4, 0, 12, 1, 7}
    z := [8]u32{}
    m := [8]u32{max(u32), max(u32), max(u32), max(u32), max(u32), max(u32), max(u32), max(u32)}
    for th in ([?]u32{0, 3, 8, 12, max(u32)}) {
        fmt.println("count_above", th, p.count_above(a, th))
        fmt.println("first_gt", th, p.first_gt(a, th))
    }
    fmt.println("count_above zeros", p.count_above(z, 0))
    fmt.println("first_gt zeros", p.first_gt(z, 0))
    fmt.println("count_above max", p.count_above(m, 0))
    for st in ([?]u32{4, 9, 12, 99}) {
        fmt.println("sum_until", st, p.sum_until(a, st))
    }
    fmt.println("sum_until max", p.sum_until(m, 5))
    fmt.println("sum_until zero-stop", p.sum_until(a, 0))
}
