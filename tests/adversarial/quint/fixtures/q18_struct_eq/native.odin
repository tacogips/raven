package fx

import "core:fmt"

qp :: proc(p: P) -> string {
    return fmt.aprintf("{{ a: %d, b: %v }}", p.a, p.b)
}

qw :: proc(w: W) -> string {
    return fmt.aprintf("{{ n: %d, o: %s, p: %s }}", w.n, qp(w.o), qp(w.p))
}

main :: proc() {
    ps := []P{{0, false}, {0, true}, {-1, false}, {99, true}}
    for x in ps {
        for y in ps {
            fmt.printf("same(%s, %s)\t{{ fault: false, ret: %v }}\n", qp(x), qp(y), same(x, y))
            w1 := W{x, y, 1}
            w2 := W{y, ps[0], 1}
            fmt.printf("differ(%s, %s)\t{{ fault: false, ret: %v }}\n", qw(w1), qw(w2), differ(w1, w2))
        }
        fmt.printf("build(%d, %v)\t{{ fault: false, ret: %s }}\n", x.a, x.b, qw(build(x.a, x.b)))
    }
    fmt.printf("build(32767, true)\t{{ fault: false, ret: %s }}\n", qw(build(32767, true)))
    for a in ([]bool{false, true}) {
        for b in ([]bool{false, true}) {
            fmt.printf("bools(%v, %v)\t{{ fault: false, ret: %v }}\n", a, b, bools(a, b))
        }
    }
}
