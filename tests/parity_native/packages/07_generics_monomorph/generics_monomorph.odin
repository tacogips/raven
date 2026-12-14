package generics_monomorph

import "raven:spec"

// Stage 12 positive corpus: concrete instantiations of a parametric struct
// and polymorphic procedures. Instantiations: Buf4_U32, Buf3_I16,
// clamp_t(u32), clamp_t(i16), buf_push/buf_total on both buffers.

Bounded_Buf :: struct($T: typeid, $N: u32) {
    data:  [N]T,
    count: u32,
}

Buf4_U32 :: Bounded_Buf(u32, 4)
Buf3_I16 :: Bounded_Buf(i16, 3)

@(raven_checked)
clamp_t :: proc(x, lo, hi: $T) -> T {
    if x < lo {
        return lo
    }
    if x > hi {
        return hi
    }
    return x
}

@(raven_checked)
buf_push :: proc(b: ^Bounded_Buf($T, $N), v: T) -> bool {
    if b.count >= N {
        return false
    }
    b.data[b.count] = v
    b.count += 1
    return true
}

@(raven_checked)
buf_total :: proc(#by_ptr b: Bounded_Buf($T, $N)) -> T {
    acc: T = 0
    i: u32 = 0
    for i < b.count {
        spec.decreases(b.count - i)
        spec.bound(4)
        acc += b.data[i]
        i += 1
    }
    return acc
}

// Concrete entry points so each instantiation is reached from a root.
@(raven_checked)
push_u32 :: proc(b: ^Buf4_U32, v: u32) -> bool {
    return buf_push(b, v)
}

@(raven_checked)
push_i16 :: proc(b: ^Buf3_I16, v: i16) -> bool {
    return buf_push(b, v)
}

@(raven_checked)
total_u32 :: proc(#by_ptr b: Buf4_U32) -> u32 {
    return buf_total(b)
}

@(raven_checked)
total_i16 :: proc(#by_ptr b: Buf3_I16) -> i16 {
    return buf_total(b)
}

@(raven_checked)
clamp_u32 :: proc(x, lo, hi: u32) -> u32 {
    return clamp_t(x, lo, hi)
}

@(raven_checked)
clamp_i16 :: proc(x, lo, hi: i16) -> i16 {
    return clamp_t(x, lo, hi)
}
