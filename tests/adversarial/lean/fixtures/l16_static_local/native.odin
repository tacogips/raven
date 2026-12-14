package fx

import "core:fmt"

main :: proc() {
    for a in ([]i32{10, 10, 10, -5}) {
        fmt.printf("next_id(%d)\t{{ fault: false, ret: %d }}\n", a, next_id(a))
        fmt.printf("plain(%d)\t{{ fault: false, ret: %d }}\tctl\n", a, plain(a))
    }
}
