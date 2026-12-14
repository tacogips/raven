package fx

import "core:fmt"

main :: proc() {
    for a in ([]i64{min(i64), -70000, -129, -1, 0, 127, 128, 65535, 1 << 40, max(i64)}) {
        fmt.printf("consts(%d)\t{{ fault: false, ret: %d }}\n", a, consts(a))
        fmt.printf("cast_forms(%d)\t{{ fault: false, ret: %d }}\n", a, cast_forms(a))
        fmt.printf("extremes(%d)\t{{ fault: false, ret: %d }}\n", u64(a), extremes(u64(a)))
        fmt.printf("folded(%d)\t{{ fault: false, ret: %d }}\n", i32(a), folded(i32(a)))
        fmt.printf("wrap_const(%d)\t{{ fault: false, ret: %d }}\n", u8(a), wrap_const(u8(a)))
        fmt.printf("unary_plus(%d)\t{{ fault: false, ret: %d }}\n", i16(a), unary_plus(i16(a)))
    }
    fmt.printf("flag(true)\t{{ fault: false, ret: %v }}\n", flag(true))
    fmt.printf("flag(false)\t{{ fault: false, ret: %v }}\n", flag(false))
}
