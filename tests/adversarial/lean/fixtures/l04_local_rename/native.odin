package fx

import "core:fmt"

main :: proc() {
    for x in ([]i32{-3, 0, 1, 3, 40}) {
        for y in ([]i32{-7, 0, 5, 1000}) {
            fmt.printf("capture(%d, %d)\t{{ fault: false, ret: %d }}\n", x, y, capture(x, y))
            fmt.printf("plain(%d, %d)\t{{ fault: false, ret: %d }}\tctl\n", x, y, plain(x, y))
        }
    }
}
