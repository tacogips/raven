package fx

import "core:fmt"

main :: proc() {
    fmt.printf("plain(1)\t{{ fault: false, ret: %d }}\tctl\n", plain(1))
    fmt.printf("add(1)\t{{ fault: false, ret: %d }}\n", add(1))
    fmt.printf("add(-7)\t{{ fault: false, ret: %d }}\n", add(-7))
}
