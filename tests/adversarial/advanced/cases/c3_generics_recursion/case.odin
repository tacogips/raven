package adv_case

import "raven:spec"

// C3: monomorphized generics at two widths and well-founded recursion (stages 11 and 12).

Buf :: struct($T: typeid, $N: u32) {
    data:  [N]T,
    count: u32,
}

B4 :: Buf(u32, 4)
B2 :: Buf(i8, 2)

push :: proc(b: ^Buf($T, $N), v: T) -> bool {
    if b.count >= N {
        return false
    }
    b.data[b.count] = v
    b.count += 1
    return true
}

pick :: proc(x, lo, hi: $T) -> T {
    if x < lo {
        return lo
    }
    if x > hi {
        return hi
    }
    return x
}

use4 :: proc(b: ^B4, v: u32) -> u32 {
    ok := push(b, v * 3000000000)
    if !ok {
        return 0
    }
    return b.data[0] + b.count
}

use2 :: proc(b: ^B2, v: i8) -> i8 {
    ok := push(b, v + 100)
    if !ok {
        return -1
    }
    return b.data[0] + b.data[1]
}

picks :: proc(a: u8, b: i16) -> i32 {
    return i32(pick(a, 250, 255) + 10) + i32(pick(b, -5, 5) * 30000)
}

gcd :: proc(a, b: u32) -> u32 {
    spec.decreases(b)
    if b == 0 {
        return a
    }
    return gcd(b, a % b)
}

is_even :: proc(n: u16) -> bool {
    spec.decreases(n)
    if n == 0 {
        return true
    }
    return is_odd(n - 1)
}

is_odd :: proc(n: u16) -> bool {
    spec.decreases(n)
    if n == 0 {
        return false
    }
    return is_even(n - 1)
}
