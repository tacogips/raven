package fx

import "core:fmt"

// field names after the documented u_ renaming, in alphabetical order
q :: proc(s: st) -> string {
    return fmt.aprintf("{{ u_done: %d, u_fault: %v, u_l1_x: %d, u_ret: %d, u_st: %d, u_val: %d }}", s.done, s.fault, s.l1_x, s.ret, s.st, s.val)
}

main :: proc() {
    for a in ([]i32{-9, 1, 6, 1000}) {
        fmt.printf("u_fault(%d, 3, 5)\t{{ fault: false, ret: %d }}\n", a, fault(a, 3, 5))
        fmt.printf("u_wrap_i32(%d)\t{{ fault: false, ret: %d }}\n", a, wrap_i32(a))
        fmt.printf("u_div_trunc(%d, 4)\t{{ fault: false, ret: %d }}\n", a, div_trunc(a, 4))
        fmt.printf("u_module(true, false, %d, 2)\t{{ fault: false, ret: %d }}\n", a, module(true, false, a, 2))
        fmt.printf("u_module(true, true, %d, 2)\t{{ fault: false, ret: %d }}\n", a, module(true, true, a, 2))
        s0 := st{done = 1, fault = true, ret = a, st = 4, val = 5, l1_x = 6}
        s := s0
        r := done(&s, a, 2, 8)
        fmt.printf("u_done(%s, %d, 2, 8)\t{{ fault: false, ret: %d, st: %s }}\n", q(s0), a, r, q(s))
    }
}
