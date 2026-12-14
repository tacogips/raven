package fx

import "core:fmt"

kn :: proc(k: Kind) -> string {
    return "Kind_Ready" if k == .Ready else "Kind_None_Yet"
}

qi :: proc(v: In) -> string {
    return fmt.aprintf("{{ a: %d, b: %v }}", v.a, v.b)
}

qo :: proc(o: Out) -> string {
    return fmt.aprintf("{{ x: %d, k: %s, in_: %s, y: %d }}", o.x, kn(o.k), qi(o.in_), o.y)
}

main :: proc() {
    fmt.printf("empty()\t{{ fault: false, ret: %s }}\n", qo(empty()))
    for v in ([]i32{-70000, -1, 0, 5, 32767, 32768}) {
        fmt.printf("partial_lit(%d)\t{{ fault: false, ret: %s }}\n", v, qo(partial_lit(v)))
        fmt.printf("nested(%d)\t{{ fault: false, ret: %d }}\n", v, nested(v))
    }
    for v in ([]i16{-5, 3, 4}) {
        fmt.printf("positional(%d)\t{{ fault: false, ret: %s }}\n", v, qi(positional(v)))
        for w in ([]In{{-5, false}, {3, false}, {4, true}, {4, false}}) {
            fmt.printf("same(%s, %s)\t{{ fault: false, ret: %v }}\n", qi(positional(v)), qi(w), same(positional(v), w))
        }
    }
}
