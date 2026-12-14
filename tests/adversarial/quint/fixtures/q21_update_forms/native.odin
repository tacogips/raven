package fx

import "core:fmt"

Fn :: proc(s: ^S, d: i32) -> i32

main :: proc() {
    names := [?]string{"assign_local", "assign_field", "other_field", "compound_field", "compound_local"}
    fns := [?]Fn{assign_local, assign_field, other_field, compound_field, compound_local}
    for s0 in ([]S{{0, 0}, {5, 7}, {-3, 100}}) {
        for d in ([]i32{-1, 0, 4}) {
            for f, i in fns {
                s := s0
                r := f(&s, d)
                fmt.printf("%s({{ m: %d, n: %d }}, %d)\t{{ fault: false, ret: %d, st: {{ m: %d, n: %d }} }}\n", names[i], s0.m, s0.n, d, r, s.m, s.n)
            }
        }
        s := s0
        r := arg_reads(&s)
        fmt.printf("arg_reads({{ m: %d, n: %d }})\t{{ fault: false, ret: %d, st: {{ m: %d, n: %d }} }}\n", s0.m, s0.n, r, s.m, s.n)
    }
}
