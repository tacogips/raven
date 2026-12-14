package fx

import "core:fmt"

main :: proc() {
    fmt.printf("min3(3, 2, 1)\t{{ fault: false, ret: %d }}\n", min3(3, 2, 1))
    fmt.printf("min3(1, 2, 3)\t{{ fault: false, ret: %d }}\n", min3(1, 2, 3))
    fmt.printf("max3(1, 2, 3)\t{{ fault: false, ret: %d }}\n", max3(1, 2, 3))
    fmt.printf("max4(1, 2, 3, 4)\t{{ fault: false, ret: %d }}\n", max4(1, 2, 3, 4))
    fmt.printf("min2(2, 1)\t{{ fault: false, ret: %d }}\tctl\n", min2(2, 1))
}
