package fx

import "core:fmt"

main :: proc() {
    fmt.printf("swap_sub(10, 3)\t{{ fault: false, ret: %d }}\n", swap_sub(10, 3))
    fmt.printf("multi_decl(4)\t{{ fault: false, ret: %d }}\n", multi_decl(4))
    fmt.printf("discard(6, 3)\t{{ fault: false, ret: %d }}\n", discard(6, 3))
    for a in ([]u16{0, 1, 9, 255, 4097, 65535}) {
        for b in ([]u16{0, 1, 5, 300, 65535}) {
            fmt.printf("compound(%d, %d)\t{{ fault: false, ret: %d }}\n", a, b, compound(a, b))
        }
    }
    for a in ([]bool{false, true}) {
        for b in ([]bool{false, true}) {
            fmt.printf("logic_assign(%v, %v)\t{{ fault: false, ret: %v }}\n", a, b, logic_assign(a, b))
        }
    }
    for a in ([]i32{-4, 2, 3, 5, 6, 100}) {
        fmt.printf("if_init(%d)\t{{ fault: false, ret: %d }}\n", a, if_init(a))
    }
}
