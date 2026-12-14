package main

// Lean x Odin differential for the rate limiter, without Quint in between.
// run.py copies this file next to copies of examples/rate_limiter/rate_limiter.odin
// and the generated Lean bindings. Every operation runs on a grid of u32
// boundary values for the argument and all four state fields, including
// states no Quint trace reaches (tokens > capacity, saturated counters).
import "core:fmt"
import "core:os"

EDGES :: [?]u32{0, 1, 2, 3, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFE, 0xFFFF_FFFF}

main :: proc() {
    if raven_initialize() != 1 { os.exit(4) }
    cases, bad := 0, 0
    for op in u8(0) ..= 3 {
        for arg in EDGES {
            for t in EDGES {
                for c in EDGES {
                    for n in EDGES {
                        for r in EDGES {
                            o := Limiter{t, c, n, r}
                            switch op {
                            case 0: limiter_init(&o, arg)
                            case 1: limiter_refill(&o, arg)
                            case 2: limiter_consume(&o, arg)
                            case 3: limiter_reset(&o)
                            }
                            l := Limiter {
                                raven_rl_tokens(op, arg, t, c, n, r),
                                raven_rl_capacity(op, arg, t, c, n, r),
                                raven_rl_consumed(op, arg, t, c, n, r),
                                raven_rl_rejected(op, arg, t, c, n, r),
                            }
                            cases += 1
                            if o != l {
                                bad += 1
                                if bad <= 5 {
                                    fmt.printfln("MISMATCH op=%d arg=%d state=%v odin=%v lean=%v", op, arg, Limiter{t, c, n, r}, o, l)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    fmt.printfln("RLDIFF cases=%d mismatches=%d", cases, bad)
    os.exit(1 if bad > 0 else 0)
}
