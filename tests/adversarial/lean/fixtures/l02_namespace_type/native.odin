package gate

import "core:fmt"

main :: proc() {
    for g in ([]Gate{{0, 0}, {1, 5}, {-40, 7}, {max(i32), min(i32)}}) {
        q := fmt.aprintf("{{ level: %d, limit: %d }}", g.level, g.limit)
        fmt.printf("use_level(%s)\t{{ fault: false, ret: %d }}\n", q, use_level(g))
        fmt.printf("use_limit(%s)\t{{ fault: false, ret: %d }}\n", q, use_limit(g))
        fmt.printf("use_other(%s)\t{{ fault: false, ret: %d }}\tctl\n", q, use_other(g))
    }
}
