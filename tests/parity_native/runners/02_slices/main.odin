package main

import "core:fmt"
import "core:os"
import p "raven:packages/02_slices"

main :: proc() {
    base := p.Buf{data = {5, 50, 7, 70, 9, 90}}
    if len(os.args) > 1 {
        n := u32(len(os.args)) // 2
        b := base
        switch os.args[1] {
        case "fault:lo_gt_hi":
            p.clamp_window(&b, n + 1, n, 10) // lo=3 > hi=2
        case "fault:hi_7":
            p.clamp_window(&b, 0, n + 5, 10) // hi=7 > 6
        case:
            os.exit(64)
        }
        return
    }
    b := base
    fmt.println("window_sum[0,6)", p.window_sum(b, 0, 6))
    fmt.println("window_sum[2,4)", p.window_sum(b, 2, 4))
    fmt.println("window_sum[3,3)", p.window_sum(b, 3, 3))
    p.clamp_window(&b, 1, 5, 10)
    fmt.println("clamp[1,5)<=10", b.data)
    p.clamp_window(&b, 0, 6, 8)
    fmt.println("clamp[0,6)<=8", b.data)
    p.clamp_window(&b, 4, 4, 0)
    fmt.println("clamp[4,4)<=0", b.data)
    xs := [3]u32{4, 5, 6}
    fmt.println("slice_sum", p.slice_sum(xs[:]))
}
