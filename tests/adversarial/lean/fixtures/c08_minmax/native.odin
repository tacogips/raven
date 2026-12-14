package fx

import "core:fmt"

main :: proc() {
    U :: []u64{0, 1, 1 << 63, max(u64) - 1, max(u64)}
    for a in U {
        for b in U {
            for c in U {
                fmt.printf("mm_u64(%d, %d, %d)\t{{ fault: false, ret: %d }}\n", a, b, c, mm_u64(a, b, c))
            }
        }
    }
    I :: []i8{-128, -1, 0, 1, 127}
    for a in I {
        for b in I {
            for c in I {
                fmt.printf("mm_i8(%d, %d, %d)\t{{ fault: false, ret: %d }}\n", a, b, c, mm_i8(a, b, c))
                fmt.printf("cl_i8(%d, %d, %d)\t{{ fault: false, ret: %d }}\n", a, b, c, cl_i8(a, b, c))
            }
        }
    }
}
