package fx

import "core:fmt"

main :: proc() {
    for v in ([]S{{0, 0}, {1, 5}, {-40, 7}}) {
        q := fmt.aprintf("{{ base: %d, top: %d }}", v.base, v.top)
        fmt.printf("by_param(%s)\t{{ fault: false, ret: %d }}\n", q, by_param(v))
        fmt.printf("plain(%s)\t{{ fault: false, ret: %d }}\tctl\n", q, plain(v))
    }
    for x in ([]i32{-9, 0, 7}) {
        fmt.printf("by_local(%d)\t{{ fault: false, ret: %d }}\n", x, by_local(x))
    }
}
