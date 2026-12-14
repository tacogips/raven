package zoo

// Broad semantic sweep of accepted constructs: scalar operators inside an advanced module, value
// semantics of arrays and structs, slices and subslices, loops, recursion and generic instances.

import "raven:spec"

Kind :: enum u8 {
    A,
    B = 5,
    C,
}

Cell :: struct {
    v:    i16,
    kind: Kind,
}

Grid :: struct {
    m:     [2][3]u32,
    cells: [3]Cell,
    n:     u32,
}

LIMIT :: 3
MASK: u8 : 0x0F

// ---- scalars (wrap mode) ----
add_i8 :: proc(a, b: i8) -> i8 { return a + b }
sub_u8 :: proc(a, b: u8) -> u8 { return a - b }
mul_i8 :: proc(a, b: i8) -> i8 { return a * b }
neg_i8 :: proc(a: i8) -> i8 { return -a }
div_i8 :: proc(a, b: i8) -> i8 { return a / b }
mod_i8 :: proc(a, b: i8) -> i8 { return a % b }
and_i8 :: proc(a, b: i8) -> i8 { return a & b }
or_i8 :: proc(a, b: i8) -> i8 { return a | b }
xor_i8 :: proc(a, b: i8) -> i8 { return a ~ b }
andnot_i8 :: proc(a, b: i8) -> i8 { return a &~ b }
not_i8 :: proc(a: i8) -> i8 { return ~a }
not_u8 :: proc(a: u8) -> u8 { return ~a & MASK }
shl_u8 :: proc(a: u8, s: u8) -> u8 { return a << s }
shr_i8 :: proc(a: i8, s: u8) -> i8 { return a >> s }
shl_i8 :: proc(a: i8, s: u8) -> i8 { return a << s }
cast_chain :: proc(x: i32) -> u64 { return u64(u8(x)) + u64(u32(i8(x))) }
cast_i64 :: proc(x: u64) -> i64 { return i64(x) }
cast_u16 :: proc(x: i64) -> u16 { return u16(x) }
cmp_i8 :: proc(a, b: i8) -> bool { return a < b || (a == b && a != 0) }
mul_u64 :: proc(a, b: u64) -> u64 { return a * b + 1 }
sub_i64 :: proc(a, b: i64) -> i64 { return a - b }
mix :: proc(a: u8, b: i16) -> i32 { return i32(a) * i32(b) - i32(LIMIT) }
kind_num :: proc(k: Kind) -> u8 { return u8(k) + 1 }
not_b :: proc(a, b: bool) -> bool { return !a != b }

@(raven_checked)
c_add_i8 :: proc(a, b: i8) -> i8 { return a + b }
@(raven_checked)
c_mul_u16 :: proc(a, b: u16) -> u16 { return a * b }
@(raven_checked)
c_neg :: proc(a: i32) -> i32 { return -a }
@(raven_checked)
c_cast :: proc(a: i32) -> u8 { return u8(a) }
@(raven_checked)
c_sub_u8 :: proc(a, b: u8) -> u8 { return a - b }

// ---- arrays and structs: value semantics ----
copy_arr :: proc(g: Grid, i: u32) -> u32 {
    a := g.m
    b := a
    b[1][i] = 99
    a[0][i] += 1
    return a[1][i] * 1000 + b[1][i] + a[0][i]
}

copy_struct :: proc(g: ^Grid) -> u32 {
    old := g^
    g.n += 1
    g.m[0][0] = 7
    g.cells[1].v = -5
    return old.n * 100 + old.m[0][0] + u32(g.n)
}

nested_write :: proc(g: ^Grid, i, j: u32, v: u32) {
    g.m[i][j] = v
    g.m[i][j] += g.m[1 - i][j]
    g.cells[j].v -= i16(v)
    g.cells[j].kind = .C
}

row_swap :: proc(g: ^Grid) {
    t := g.m[0]
    g.m[0] = g.m[1]
    g.m[1] = t
}

ret_arr :: proc(a: [3]u8, k: u8) -> [3]u8 {
    r := a
    r[1] = k
    return r
}

use_ret :: proc(a: [3]u8) -> u32 {
    r := ret_arr(a, 9)
    return u32(r[0]) + u32(r[1]) * 10 + u32(a[1]) * 100
}

lit_arr :: proc(k: u32) -> u32 {
    a := [4]u32{k, 2, 0, 0}
    c := Cell{kind = .B}
    return a[0] + a[1] * 10 + a[2] * 100 + a[3] * 1000 + u32(u8(c.kind)) + u32(c.v)
}

neg_index :: proc(g: Grid, i: i32) -> u32 {
    return g.m[0][i]
}

big_index :: proc(g: Grid, i: u64) -> u32 {
    return g.m[0][i]
}

i8_index :: proc(g: Grid, i: i8) -> u32 {
    return g.m[1][i]
}

kind_switch :: proc(c: Cell) -> i32 {
    switch c.kind {
    case .A:
        return i32(c.v)
    case .B:
        if c.v < 0 {
            return -1
        }
    case .C:
        return 3
    }
    return 100
}

int_switch :: proc(x: i8) -> i32 {
    r: i32 = 0
    switch x {
    case -128:
        r = 1
    case 0, 1, 2:
        r = 2
    case 127:
        r = 3
    case:
        r = 4
    }
    return r
}

// ---- slices ----
set_all :: proc(xs: []u32, v: u32) {
    n := u32(len(xs))
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        spec.bound(8)
        xs[i] = v + i
        i += 1
    }
}

mid :: proc(g: ^Grid, lo, hi: u32) {
    set_all(g.m[1][lo:hi], 100)
}

sub_sub :: proc(xs: []u32, lo, hi: u32) {
    set_all(xs[lo:hi][1:], 50)
}

tail :: proc(xs: []u32, lo: u32) {
    set_all(xs[lo:], 7)
}

head :: proc(xs: []u32, hi: u32) {
    set_all(xs[:hi], 7)
}

sum :: proc(xs: []u32) -> u32 {
    n := u32(len(xs))
    acc: u32 = 0
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        spec.bound(8)
        acc += xs[i]
        i += 1
    }
    return acc
}

sum_part :: proc(g: ^Grid, lo, hi: u32) -> u32 {
    return sum(g.m[0][lo:hi]) + sum(g.m[1][:])
}

len_i8 :: proc(xs: []u32) -> i8 {
    return i8(len(xs))
}

cells_set :: proc(cs: []Cell, k: Kind) {
    n := u32(len(cs))
    for i in u32(0) ..< n {
        spec.bound(4)
        cs[i].kind = k
        cs[i].v += i16(i)
    }
}

cells_mid :: proc(g: ^Grid, lo: u32) {
    cells_set(g.cells[lo:], .B)
}

// ---- loops ----

down_signed :: proc(n: i8) -> i32 {
    acc: i32 = 0
    i := n
    for i > -3 {
        spec.decreases(i + 3)
        spec.bound(8)
        acc += i32(i)
        i -= 1
    }
    return acc
}

nested :: proc(g: ^Grid, stop: u32) -> u32 {
    c: u32 = 0
    for i in u32(0) ..< 2 {
        for j in u32(0) ..< 3 {
            if g.m[i][j] == stop {
                break
            }
            if g.m[i][j] > 50 {
                continue
            }
            g.m[i][j] += 1
            c += 1
            if c == 5 {
                return 77
            }
        }
        g.n += 10
    }
    return c
}

loop_switch :: proc(xs: [4]i8) -> i32 {
    acc: i32 = 0
    for i in u32(0) ..< 4 {
        switch xs[i] {
        case 0:
            continue
        case -1:
            return acc - 1000
        case:
            acc += i32(xs[i])
        }
        acc += 100
    }
    return acc
}

bound_edge :: proc(n: u32) -> u32 {
    c: u32 = 0
    i: u32 = 0
    for i < n {
        spec.bound(4)
        i += 1
        c += i
    }
    return c
}

measure_edge :: proc(n, step: u32) -> u32 {
    c: u32 = 0
    i := n
    for i > 0 {
        spec.decreases(i)
        spec.bound(6)
        if i < step {
            break
        }
        i -= step
        c += 1
    }
    return c
}

// ---- recursion ----
down :: proc(n: u32) -> u32 {
    spec.decreases(n)
    spec.bound(4)
    if n == 0 {
        return 0
    }
    return 1 + down(n - 1)
}

fib :: proc(n: u8) -> u32 {
    spec.decreases(n)
    spec.bound(8)
    if n < 2 {
        return u32(n)
    }
    return fib(n - 1) + fib(n - 2)
}

ping :: proc(g: ^Grid, n: u32) {
    spec.decreases(n)
    spec.bound(8)
    if n == 0 {
        return
    }
    g.n += n
    pong(g, n - 1)
}

pong :: proc(g: ^Grid, n: u32) {
    spec.decreases(n)
    spec.bound(8)
    if n == 0 {
        return
    }
    g.m[0][n % 3] += 1
    ping(g, n - 1)
}

rec_slice :: proc(xs: []u32, i: u32) {
    spec.decreases(u32(len(xs)) - i)
    spec.bound(8)
    if i >= u32(len(xs)) {
        return
    }
    xs[i] = i * 2
    rec_slice(xs, i + 1)
}

stuck :: proc(n: u32) -> u32 {
    spec.decreases(n)
    spec.bound(4)
    if n == 0 {
        return 0
    }
    if n == 3 {
        return stuck(n)
    }
    return stuck(n - 1)
}

// ---- generics ----
Stack :: struct($T: typeid, $N: u32) {
    items: [N]T,
    top:   u32,
}

push :: proc(s: ^Stack($T, $N), v: T) -> bool {
    if s.top >= N {
        return false
    }
    s.items[s.top] = v
    s.top += 1
    return true
}

clamp_t :: proc(x, lo, hi: $T) -> T {
    if x < lo {
        return lo
    }
    if x > hi {
        return hi
    }
    return x
}

S2 :: Stack(i8, 2)
S3 :: Stack(Cell, 3)

push2 :: proc(s: ^S2, v: i8) -> bool {
    return push(s, clamp_t(v, -5, 5))
}

push3 :: proc(s: ^S3, v: i16) -> bool {
    return push(s, Cell{v = clamp_t(v, -500, 500), kind = .C})
}

clamp_u :: proc(x: u64) -> u64 {
    return clamp_t(x, 10, 20)
}
