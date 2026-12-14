package main

import "core:fmt"
import p "raven:packages/05_recursion_bounded"

main :: proc() {
    pairs := [?][2]u32{{48, 18}, {18, 48}, {0, 0}, {7, 0}, {0, 9}, {17, 5}, {832040, 514229},{max(u32), max(u32) - 1}}
    for pr in pairs {
        fmt.println("gcd", pr[0], pr[1], p.gcd_u32(pr[0], pr[1]))
    }
    for n in ([?]u16{0, 1, 2, 7, 10, 15, 16}) {
        fmt.println("even/odd", n, p.is_even_u16(n), p.is_odd_u16(n))
    }
}
