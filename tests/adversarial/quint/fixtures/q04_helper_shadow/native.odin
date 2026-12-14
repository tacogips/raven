package fx

import "core:fmt"

main :: proc() {
    for p in ([]i32{-100, -7, -1, 0, 1, 7, 16, 1000, max(i32)}) {
        fmt.printf("mix(%d)\t{{ fault: false, ret: %d }}\n", p, mix(p))
    }
}
