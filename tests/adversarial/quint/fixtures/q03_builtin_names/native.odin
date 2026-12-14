package fx

import "core:fmt"

main :: proc() {
    for a in ([]i32{-5, 1, 2, 50, 100, 1000}) {
        fmt.printf("use_all(%d)\t{{ fault: false, ret: %d }}\n", a, use_all(a))
        fmt.printf("eq(%d, 2)\t{{ fault: false, ret: %v }}\n", a, eq(a, 2))
        fmt.printf("params(%d, 7, 9)\t{{ fault: false, ret: %d }}\n", a, params(a, 7, 9))
    }
}
