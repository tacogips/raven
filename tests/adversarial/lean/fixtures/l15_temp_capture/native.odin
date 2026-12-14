package fx

import "core:fmt"

q :: proc(s: S) -> string {
    return fmt.aprintf("{{ A: %s, n: %d }}", "lean:.A" if s.A == .A else "lean:.B", s.n)
}

main :: proc() {
    for s0 in ([]S{{.B, 0}, {.A, 4}, {.B, -9}}) {
        s := s0
        set_a(&s)
        fmt.printf("set_a(%s)\t{{ fault: false, st: %s }}\n", q(s0), q(s))
        s = s0
        set_plain(&s)
        fmt.printf("set_plain(%s)\t{{ fault: false, st: %s }}\tctl\n", q(s0), q(s))
    }
}
