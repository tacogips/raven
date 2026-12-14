package fx

import "core:fmt"

main :: proc() {
    for x in ([]i32{-4, 0, 3, 46341}) {
        fmt.printf("fläche(%d, %d)\t{{ fault: false, ret: %d }}\n", x, x + 2, fläche(x, x + 2))
        fmt.printf("lesen({{ größe: %d }})\t{{ fault: false, ret: %d }}\n", x, lesen(Maß{x}))
    }
}
