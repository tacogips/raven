package fx

import "core:fmt"

main :: proc() {
    fmt.printf("use_default(3)\t{{ fault: false, ret: %d }}\n", use_default(3))
    fmt.printf("use_named(3, 10)\t{{ fault: false, ret: %d }}\n", use_named(3, 10))
    fmt.printf("use_plain(3, 10)\t{{ fault: false, ret: %d }}\tctl\n", use_plain(3, 10))
}
