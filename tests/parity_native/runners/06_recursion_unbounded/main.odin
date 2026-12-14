package main

import "core:fmt"
import p "raven:packages/06_recursion_unbounded"

main :: proc() {
    pairs := [?][2]u32{{48, 18}, {0, 0}, {7, 0}, {2971215073, 1836311903}, {max(u32), max(u32) - 1}, {4294967295, 1}, {1000000007, 998244353}}
    for pr in pairs {
        fmt.println("gcd_unbounded", pr[0], pr[1], p.gcd_unbounded(pr[0], pr[1]))
    }
}
