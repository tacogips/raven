package fx

import "core:fmt"

main :: proc() {
    for a in ([]u8{0, 1, 127, 128, 200, 255}) {
        for b in ([]u8{0, 1, 55, 127, 128, 255}) {
            fmt.printf("wadd(%d, %d)\t{{ fault: false, ret: %d }}\n", a, b, wadd(a, b))
            if u16(a) + u16(b) <= 255 {
                fmt.printf("add(%d, %d)\t{{ fault: false, ret: %d }}\n", a, b, add(a, b))
            }
            if u16(wadd(a, b) / 2) + u16(a / 2) + u16(b / 2) <= 255 {
                fmt.printf("mix(%d, %d)\t{{ fault: false, ret: %d }}\n", a, b, mix(a, b))
            }
        }
    }
    for a in ([]i32{min(i32) + 1, -1, 0, 1, max(i32)}) {
        fmt.printf("neg(%d)\t{{ fault: false, ret: %d }}\n", a, neg(a))
    }
    for t in ([]i16{-181, -1, 0, 1, 181}) {
        for k in ([]i16{-181, -1, 0, 1, 181}) {
            s := C{t}
            r := scale(&s, k)
            fmt.printf("scale({{ t: %d }}, %d)\t{{ fault: false, ret: %d, st: {{ t: %d }} }}\n", t, k, r, s.t)
        }
    }
}
