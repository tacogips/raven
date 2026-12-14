package fx

import "core:fmt"

main :: proc() {
    s := S{250}
    r := caller(&s, 9)
    fmt.printf("caller({{ n: 250 }}, 9)\t{{ fault: false, ret: %d, st: {{ n: %d }} }}\n", r, s.n)
    noop(&s)
    fmt.printf("noop({{ n: 250 }})\t{{ fault: false, st: {{ n: %d }} }}\n", s.n)
    fmt.printf("nothing\t{{ fault: false }}\n")
    fmt.printf("unit(3)\t{{ fault: false }}\n")
    fmt.printf("use_chk(6, 3)\t{{ fault: false, ret: %d }}\n", use_chk(6, 3))
}
