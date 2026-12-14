package fx

import "core:fmt"

main :: proc() {
    fmt.printf("fx(254)\t{{ fault: false, ret: %d }}\n", fx(254))
    fmt.printf("fx(1)\t{{ fault: false, ret: %d }}\n", fx(1))
}
