package fx

import "core:fmt"

op_name :: proc(op: Op) -> string {
    switch op {
    case .Add:
        return "Op_Add"
    case .Sub:
        return "Op_Sub"
    case .Neg:
        return "Op_Neg"
    case .Halt:
        return "Op_Halt"
    }
    return "?"
}

// Quint prints record fields in alphabetical order.
q :: proc(s: Acc) -> string {
    return fmt.aprintf("{{ hist: {{ a: %d, b: %d }}, last: %s, n: %d, v: %d }}", s.hist.a, s.hist.b, op_name(s.last), s.n, s.v)
}

STATES :: []Acc {
    {},
    {v = 5, n = 1, last = .Sub, hist = {a = 7, b = -7}},
    {v = max(i32), n = 255, last = .Halt, hist = {a = max(i16), b = min(i16)}},
    {v = min(i32), n = 0, last = .Neg, hist = {a = -1, b = 0}},
    {v = -40000, n = 3, last = .Add, hist = {a = 30000, b = 30000}},
}
OPS :: []Op{.Add, .Sub, .Neg, .Halt}
XS :: []i32{min(i32), -70000, -1, 0, 1, 100, 101, 65536, max(i32)}

main :: proc() {
    for s0 in STATES {
        fmt.printf("peek(%s)\t{{ fault: false, ret: %d }}\n", q(s0), peek(s0))
        fmt.printf("swap({{ a: %d, b: %d }})\t{{ fault: false, ret: {{ a: %d, b: %d }} }}\n", s0.hist.a, s0.hist.b, swap(s0.hist).a, swap(s0.hist).b)
        for keep in ([]bool{false, true}) {
            s := s0
            reset(&s, keep)
            fmt.printf("reset(%s, %v)\t{{ fault: false, st: %s }}\n", q(s0), keep, q(s))
        }
        for x in XS {
            for op in OPS {
                s := s0
                r := push(&s, op, x)
                fmt.printf("push(%s, %s, %d)\t{{ fault: false, ret: %d, st: %s }}\n", q(s0), op_name(op), x, r, q(s))
                s = s0
                r = twice(&s, op, x)
                fmt.printf("twice(%s, %s, %d)\t{{ fault: false, ret: %d, st: %s }}\n", q(s0), op_name(op), x, r, q(s))
            }
            s := s0
            set_if(&s, x)
            fmt.printf("set_if(%s, %d)\t{{ fault: false, st: %s }}\n", q(s0), x, q(s))
            s = s0
            r := chain(&s, x)
            fmt.printf("chain(%s, %d)\t{{ fault: false, ret: %d, st: %s }}\n", q(s0), x, r, q(s))
        }
    }
}
