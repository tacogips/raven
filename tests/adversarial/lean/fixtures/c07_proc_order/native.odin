package fx

import "core:fmt"

main :: proc() {
    for a in ([]i32{-9, 0, 7, max(i32)}) {
        for b in ([]i32{-2, 1, 3}) {
            fmt.printf("top(%d, %d)\t{{ fault: false, ret: %d }}\n", a, b, top(a, b))
        }
    }
    for n in ([]u16{0, 9, 65535}) {
        for d in ([]u16{1, 7, 300}) {
            s := S{n}
            r := upd_top(&s, d)
            fmt.printf("upd_top({{ n: %d }}, %d)\t{{ fault: false, ret: %d, st: {{ n: %d }} }}\n", n, d, r, s.n)
        }
    }
}
