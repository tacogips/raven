package range_bounds

import "raven:spec"

// Odin evaluates the bounds of a range loop once, before the first iteration.

shrink :: proc(n: u32) -> u32 {
    hi := n
    c: u32 = 0
    for i in u32(0) ..< hi {
        spec.bound(16)
        if hi > 1 {
            hi -= 1
        }
        c += 1
    }
    return c
}

grow :: proc(n: u8) -> u32 {
    lo: u8 = 0
    hi := n
    c: u32 = 0
    for i in lo ..= hi {
        spec.bound(16)
        if hi < 12 {
            hi += 1
        }
        c += u32(i)
    }
    return c
}

// inclusive range that ends at the maximum of the type
top :: proc(lo: u8) -> u32 {
    c: u32 = 0
    for i in lo ..= 255 {
        spec.bound(16)
        c += u32(i)
    }
    return c
}

top_static :: proc(k: u32) -> u32 {
    c: u32 = k
    for i in u8(250) ..= 255 {
        c += u32(i)
    }
    return c
}

// empty and reversed ranges
empty :: proc(lo, hi: i8) -> i32 {
    c: i32 = 0
    for i in lo ..< hi {
        spec.bound(16)
        c += i32(i)
    }
    return c
}
