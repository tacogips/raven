package fx

import "core:fmt"

main :: proc() {
    for a in ([]i8{-128, -2, -1, 0, 1, 99, 100, 127}) {
        fmt.printf("ranges(%d)\t{{ fault: false, ret: %d }}\n", a, ranges(a))
    }
    for a in ([]u8{0, 2, 3, 4, 5, 6, 255}) {
        fmt.printf("default_first(%d)\t{{ fault: false, ret: %d }}\n", a, default_first(a))
        fmt.printf("init_switch(%d)\t{{ fault: false, ret: %d }}\n", a, init_switch(a))
    }
    fmt.printf("cond_switch(2, 1)\t{{ fault: false, ret: %d }}\n", cond_switch(2, 1))
    fmt.printf("cond_switch(1, 1)\t{{ fault: false, ret: %d }}\n", cond_switch(1, 1))
    fmt.printf("cond_switch(0, 1)\t{{ fault: false, ret: %d }}\n", cond_switch(0, 1))
    fmt.printf("bool_switch(true)\t{{ fault: false, ret: %d }}\n", bool_switch(true))
    fmt.printf("bool_switch(false)\t{{ fault: false, ret: %d }}\n", bool_switch(false))
}
