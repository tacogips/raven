package fx

import "core:fmt"

main :: proc() {
    fmt.printf("named(1)\t{{ fault: false, ret: %d }}\n", named(1))
    fmt.printf("named(9)\t{{ fault: false, ret: %d }}\n", named(9))
    fmt.printf("tern(1, 2)\t{{ fault: false, ret: %d }}\n", tern(1, 2))
    fmt.printf("tern_c(1, 5)\t{{ fault: false, ret: %d }}\n", tern_c(1, 5))
}
