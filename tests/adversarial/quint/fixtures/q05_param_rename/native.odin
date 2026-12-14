package fx

import "core:fmt"

main :: proc() {
    fmt.printf("sub(10, 3)\t{{ fault: false, ret: %d }}\n", sub(10, 3))
    fmt.printf("sub(3, 10)\t{{ fault: false, ret: %d }}\n", sub(3, 10))
    fmt.printf("sub_rev(10, 3)\t{{ fault: false, ret: %d }}\tctl\n", sub_rev(10, 3))
    fmt.printf("x(1)\t{{ fault: false, ret: %d }}\tctl\n", x(1))
}
