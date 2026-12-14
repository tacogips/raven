package main

import "core:fmt"
import p "raven:packages/07_generics_monomorph"

main :: proc() {
    fmt.println("clamp_u32", p.clamp_u32(5, 10, 20), p.clamp_u32(15, 10, 20), p.clamp_u32(25, 10, 20))
    fmt.println("clamp_i16", p.clamp_i16(-5, -3, 3), p.clamp_i16(0, -3, 3), p.clamp_i16(32767, -3, 3))

    b: p.Buf4_U32
    for v in ([?]u32{4000000000, 200000000, 7, 9, 11}) {
        fmt.println("push_u32", v, p.push_u32(&b, v), b.count)
    }
    fmt.println("buf4", b.data, b.count)
    // u32 total of the first two wide values would overflow u32; keep in-domain.
    c: p.Buf4_U32
    _ = p.push_u32(&c, 4000000000)
    _ = p.push_u32(&c, 200000000)
    _ = p.push_u32(&c, 94967295)
    fmt.println("total_u32", p.total_u32(c))

    d: p.Buf3_I16
    for v in ([?]i16{30000, -30000, 123, 5}) {
        fmt.println("push_i16", v, p.push_i16(&d, v), d.count)
    }
    fmt.println("buf3", d.data, d.count)
    fmt.println("total_i16", p.total_i16(d))
}
