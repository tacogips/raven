package fx

import "core:fmt"

main :: proc() {
    B :: []bool{false, true}
    for a in B {
        for b in B {
            fmt.printf("logic(%v, %v)\t{{ fault: false, ret: %v }}\n", a, b, logic(a, b))
            for v in ([]i32{-5, 0, 9}) {
                fmt.printf("uses(%v, %v, %d)\t{{ fault: false, ret: %d }}\n", a, b, v, uses(a, b, v))
            }
        }
    }
    for x in ([]i32{-300, -1, 0, 60, 99}) {
        for y in ([]i32{-60, 0, 41, 300}) {
            fmt.printf("arith({{ le: %d }}, {{ hAdd: %d }}, Neg_neg)\t{{ fault: false, ret: %d }}\n", x, y, arith(LE{x}, HAdd{y}, .neg))
            fmt.printf("arith({{ le: %d }}, {{ hAdd: %d }}, Neg_other)\t{{ fault: false, ret: %d }}\n", x, y, arith(LE{x}, HAdd{y}, .other))
        }
    }
}
