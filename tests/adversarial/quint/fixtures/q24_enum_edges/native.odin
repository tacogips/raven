package fx

import "core:fmt"

en :: proc(e: E) -> string {
    switch e {
    case .Lo:
        return "E_Lo"
    case .Mid:
        return "E_Mid"
    case .Hi:
        return "E_Hi"
    }
    return "?"
}

bn :: proc(b: Big) -> string {
    return b == .Z ? "Big_Z" : "Big_Top"
}

main :: proc() {
    for e in ([]E{.Lo, .Mid, .Hi}) {
        fmt.printf("to_i(%s)\t{{ fault: false, ret: %d }}\n", en(e), to_i(e))
        fmt.printf("to_u(%s)\t{{ fault: false, ret: %d }}\n", en(e), to_u(e))
        fmt.printf("sw(%s)\t{{ fault: false, ret: %s }}\n", en(e), en(sw(e)))
        fmt.printf("is_default(%s)\t{{ fault: false, ret: %v }}\n", en(e), is_default(e))
    }
    for b in ([]Big{.Z, .Top}) {
        fmt.printf("big(%s)\t{{ fault: false, ret: %d }}\n", bn(b), big(b))
        fmt.printf("big_i(%s)\t{{ fault: false, ret: %d }}\n", bn(b), big_i(b))
    }
    fmt.printf("pick(false)\t{{ fault: false, ret: %s }}\n", bn(pick(false)))
    fmt.printf("pick(true)\t{{ fault: false, ret: %s }}\n", bn(pick(true)))
}
