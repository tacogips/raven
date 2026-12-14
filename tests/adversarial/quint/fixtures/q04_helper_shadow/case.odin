package fx

// Package-level names that equal the parameter and lambda names of the
// extractor's helper definitions (a, b, x, y, v, i, n, op, acc, bits, modulus,
// ua, ub). The helpers are used by `mix`.
a :: 3
b :: i32(5)
n :: 2

x :: proc(p: i32) -> i32 {
    return p / b
}

acc :: proc(p: i32) -> i32 {
    return p & 0x0F
}

i :: proc(p: i32) -> i32 {
    return p << n
}

modulus :: proc(p: i32) -> i32 {
    return p % a
}

mix :: proc(p: i32) -> i32 {
    return x(p) + acc(p) + i(p) + modulus(p) + min(p, b)
}
