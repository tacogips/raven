package generics

import "raven:spec"

// Stage 12 positive corpus beyond tests/parity_native/packages/07: parametric structs with type and
// constant parameters (also nested), polymorphic procedures with inferred (`$T`, `^S($A, $B)`, `[$N]$T`,
// `[]$T`) and explicit (`$T: typeid`, `$N: u32`) parameters, generic calls between generics and a
// recursive generic. Genuine Odin: checked by the real compiler and compared with the native build.

Pair :: struct($A: typeid, $B: typeid) {
    first:  A,
    second: B,
}

Wrapped :: struct($T: typeid, $N: u32) {
    inner: Pair(T, [N]T),
}

PU8 :: Pair(u8, u8)
PMix :: Pair(i16, u32)

@(raven_checked)
first_of :: proc(p: Pair($A, $B)) -> A {
    return p.first
}

@(raven_checked)
second_of :: proc(p: Pair($A, $B)) -> B {
    return p.second
}

@(raven_checked)
set_first :: proc(p: ^Pair($A, $B), v: A) {
    p.first = v
}

@(raven_checked)
swap_halves :: proc(p: ^Pair($T, $T2), a: T, b: T2) -> bool {
    p.first = a
    p.second = b
    return true
}

@(raven_checked)
add_t :: proc(a, b: $T) -> T {
    return a + b
}

@(raven_checked)
twice :: proc(x: $T) -> T {
    return add_t(x, x)
}

@(raven_checked)
sum_arr :: proc(xs: [$N]$T) -> T {
    acc: T = 0
    for i in u32(0) ..< u32(N) {
        acc += xs[i]
    }
    return acc
}

@(raven_checked)
len_of :: proc(xs: []$T) -> u32 {
    return u32(len(xs))
}

@(raven_checked)
convert :: proc($T: typeid, x: u64) -> T {
    return T(x)
}

@(raven_checked)
bump :: proc($N: u32, x: u32) -> u32 {
    return x + N
}

@(raven_checked)
pow_t :: proc(base: $T, e: u32) -> T {
    spec.decreases(e)
    spec.bound(8)
    if e == 0 {
        return 1
    }
    return base * pow_t(base, e - 1)
}

// ---- concrete entry points

@(raven_checked)
first_u8 :: proc(p: PU8) -> u8 {
    return first_of(p)
}

@(raven_checked)
first_mix :: proc(p: PMix) -> i16 {
    return first_of(p)
}

@(raven_checked)
second_mix :: proc(p: PMix) -> u32 {
    return second_of(p)
}

@(raven_checked)
set_u8 :: proc(p: ^PU8, v: u8) {
    set_first(p, v)
}

@(raven_checked)
fill_mix :: proc(p: ^PMix, a: i16, b: u32) -> bool {
    return swap_halves(p, a, b)
}

@(raven_checked)
twice_u16 :: proc(x: u16) -> u16 {
    return twice(x)
}

@(raven_checked)
twice_i8 :: proc(x: i8) -> i8 {
    return twice(x)
}

@(raven_checked)
sum4_u16 :: proc(xs: [4]u16) -> u16 {
    return sum_arr(xs)
}

@(raven_checked)
sum3_i32 :: proc(xs: [3]i32) -> i32 {
    return sum_arr(xs)
}

@(raven_checked)
wrapped_sum :: proc(w: Wrapped(u16, 3)) -> u16 {
    return sum_arr(w.inner.second)
}

@(raven_checked)
slice_len :: proc(xs: []u8) -> u32 {
    return len_of(xs)
}

@(raven_checked)
narrow :: proc(x: u64) -> u8 {
    return convert(u8, x)
}

@(raven_checked)
bump5 :: proc(x: u32) -> u32 {
    return bump(5, x)
}

@(raven_checked)
bump7 :: proc(x: u32) -> u32 {
    return bump(7, x)
}

@(raven_checked)
pow_u8 :: proc(b: u8, e: u32) -> u8 {
    return pow_t(b, e)
}

@(raven_checked)
pow_i32 :: proc(b: i32, e: u32) -> i32 {
    return pow_t(b, e)
}
