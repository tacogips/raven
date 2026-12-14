package fx

import "core:fmt"

kn :: proc(k: Kind) -> string {
    switch k {
    case .A:
        return "Kind_A"
    case .B:
        return "Kind_B"
    case .C:
        return "Kind_C"
    }
    return "?"
}

q :: proc(s: S) -> string {
    return fmt.aprintf("{{ n: %d, k: %s }}", s.n, kn(s.k))
}

main :: proc() {
    for s0 in ([]S{{0, .A}, {5, .B}, {-9, .C}, {max(i32), .A}}) {
        for x in ([]i32{-4, 0, 1, 70}) {
            s := s0
            r := two_returns(&s, x)
            fmt.printf("two_returns(%s, %d)\t{{ fault: false, ret: %d, st: %s }}\n", q(s0), x, r, q(s))
            s = s0
            r = three_returns(&s, x)
            fmt.printf("three_returns(%s, %d)\t{{ fault: false, ret: %d, st: %s }}\n", q(s0), x, r, q(s))
            s = s0
            r = outer_dest(&s, x)
            fmt.printf("outer_dest(%s, %d)\t{{ fault: false, ret: %d, st: %s }}\n", q(s0), x, r, q(s))
            s = s0
            r = twice(&s, x)
            fmt.printf("twice(%s, %d)\t{{ fault: false, ret: %d, st: %s }}\n", q(s0), x, r, q(s))
        }
    }
}
