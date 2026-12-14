package fx

import "core:fmt"

main :: proc() {
    for a in ([]i32{-7, -1, 0, 7, 300}) {
        for b in ([]i32{-3, 2, 5}) {
            fmt.printf("fmod(%d, %d)\t{{ fault: false, ret: %d }}\n", a, b, fmod(a, b))
        }
        fmt.printf("uplus(%d)\t{{ fault: false, ret: %d }}\n", a, uplus(a))
        fmt.printf("cast_kw(%d)\t{{ fault: false, ret: %d }}\n", a, cast_kw(a))
        fmt.printf("lits(%d)\t{{ fault: false, ret: %d }}\n", a, lits(a))
        fmt.printf("call_field(%d)\t{{ fault: false, ret: %d }}\n", a, call_field(i16(a)))
    }
    for a in ([]i8{-128, -1, 0, 127}) {
        fmt.printf("trans(%d)\t{{ fault: false, ret: %d }}\n", a, trans(a))
    }
    for a in ([]bool{false, true}) {
        for b in ([]bool{false, true}) {
            fmt.printf("bool_bits(%v, %v)\t{{ fault: false, ret: %v }}\n", a, b, bool_bits(a, b))
        }
    }
}
