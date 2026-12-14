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

OPS :: []Op{.Add, .Sub, .Neg, .Halt}
BOOLS :: []bool{false, true}

main :: proc() {
    for a in ([]i32{min(i32) + 1, -101, -100, -99, -1, 0, 1, 50, max(i32) / 2}) {
        fmt.printf("classify(%d)\t{{ fault: false, ret: %d }}\n", a, classify(a))
    }
    for a in ([]i32{-2, -1, 0, 1, 5, 6}) {
        for b in ([]i32{-1, 0, 1}) {
            fmt.printf("early(%d, %d)\t{{ fault: false, ret: %d }}\n", a, b, early(a, b))
            fmt.printf("guard_chain(%d, %d)\t{{ fault: false, ret: %v }}\n", a, b, guard_chain(a, b))
        }
    }
    for op in OPS {
        fmt.printf("op_apply(%s, 9, -4)\t{{ fault: false, ret: %d }}\n", op_name(op), op_apply(op, 9, -4))
        fmt.printf("op_apply(%s, %d, 1)\t{{ fault: false, ret: %d }}\n", op_name(op), max(i32), op_apply(op, max(i32), 1))
        fmt.printf("op_code(%s)\t{{ fault: false, ret: %d }}\n", op_name(op), op_code(op))
        fmt.printf("next_op(%s)\t{{ fault: false, ret: %s }}\n", op_name(op), op_name(next_op(op)))
        for other in OPS {
            fmt.printf("op_rank(%s, %s)\t{{ fault: false, ret: %v }}\n", op_name(op), op_name(other), op_rank(op, other))
        }
        for k in u8(0) ..< 3 {
            fmt.printf("nested_switch(%s, %d)\t{{ fault: false, ret: %d }}\n", op_name(op), k, nested_switch(op, k))
        }
    }
    for a in ([]i8{-128, -127, -1, 0, 126, 127}) {
        fmt.printf("edges(%d)\t{{ fault: false, ret: %d }}\n", a, edges(a))
    }
    for a in BOOLS {
        for b in BOOLS {
            for c in BOOLS {
                for n in ([]u8{0, 200, 255}) {
                    fmt.printf("deep(%v, %v, %v, %d)\t{{ fault: false, ret: %d }}\n", a, b, c, n, deep(a, b, c, n))
                }
            }
        }
    }
}
