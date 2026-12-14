package arrays

import "raven:spec"

// Stage 10 positive corpus (native Odin, checked by `odin check` and run
// against the IR evaluator by ir/adv_tests): nested arrays, arrays of structs,
// array value semantics, literals, len conversions, slices (read and write-back),
// while loops with a measure or bound, and range loops.

Color :: enum u8 {
    Red,
    Green,
}

Pair :: struct {
    a: u8,
    b: u8,
}

Row :: [3]u8

Mat :: struct {
    rows:  [2]Row,
    pairs: [2]Pair,
    flags: [4]bool,
}

@(raven_checked)
mat_get :: proc(m: Mat, r, c: u32) -> u8 {
    return m.rows[r][c]
}

@(raven_checked)
mat_set :: proc(m: ^Mat, r, c: u32, v: u8) {
    m.rows[r][c] = v
}

@(raven_checked)
pair_bump :: proc(m: ^Mat, i: u8) {
    m.pairs[i].a += 1
    m.pairs[i].b += m.pairs[i].a
}

@(raven_checked)
flag_toggle :: proc(m: ^Mat, i: i32) {
    m.flags[i] = !m.flags[i]
}

// Arrays and structs holding arrays are copied by value.
@(raven_checked)
copy_semantics :: proc(m: Mat) -> u8 {
    c := m
    c.rows[0][0] = 99
    d := m.rows
    d[1][2] = 7
    return m.rows[0][0] + m.rows[1][2] + c.rows[0][0] / 99 + d[1][2] / 7
}

@(raven_checked)
make_row :: proc(a: u8) -> Row {
    return Row{a, a + 1, a + 2}
}

@(raven_checked)
row_sum :: proc(a: u8) -> u32 {
    r := make_row(a)
    return u32(r[0]) + u32(r[1]) + u32(r[2])
}

@(raven_checked)
partial_lit :: proc(x: u8) -> u32 {
    a := [4]u8{x, 2, 3, 4}
    z := [3]u8{}
    return u32(a[0]) + u32(a[1]) + u32(a[2]) + u32(a[3]) + u32(z[0]) + u32(z[2])
}

@(raven_checked)
zero_len :: proc() -> u8 {
    z: [3]u8
    return z[0] + u8(len(z))
}

@(raven_checked)
pick :: proc(i: u32) -> Color {
    cs := [2]Color{.Green, .Red}
    return cs[i]
}

@(raven_checked)
len_u8 :: proc(xs: []u8) -> u8 {
    return u8(len(xs))
}

@(raven_checked)
sum_range :: proc(a: [4]u8, n: u8) -> u32 {
    total: u32 = 0
    for i in u8(0) ..< n {
        total += u32(a[i])
    }
    return total
}

@(raven_checked)
find_first :: proc(a: [4]u8, x: u8) -> u8 {
    i: u8 = 0
    for i < 4 {
        spec.decreases(4 - i)
        if a[i] == x {
            return i
        }
        i += 1
    }
    return 255
}

@(raven_checked)
slice_total :: proc(xs: []u8) -> u32 {
    total: u32 = 0
    n := u32(len(xs))
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        total += u32(xs[i])
        i += 1
    }
    return total
}

@(raven_checked)
tail_total :: proc(xs: []u8, from: u32) -> u32 {
    return slice_total(xs[from:])
}

@(raven_checked)
head_total :: proc(xs: []u8, to: u32) -> u32 {
    return slice_total(xs[:to])
}

@(raven_checked)
fill :: proc(xs: []u8, v: u8) {
    n := u32(len(xs))
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        xs[i] = v
        i += 1
    }
}

// The write-back requirement propagates to the caller's slice parameter.
@(raven_checked)
fill_tail :: proc(xs: []u8, from: u32, v: u8) {
    fill(xs[from:], v)
}

@(raven_checked)
fill_row :: proc(m: ^Mat, r: u32, v: u8) {
    fill(m.rows[r][:], v)
}

@(raven_checked)
idx3 :: proc(i: u32) -> u32 {
    return i % 3
}

// The index expression is evaluated once for the read and the write.
@(raven_checked)
bump_via :: proc(m: ^Mat, i: u32) {
    m.rows[0][idx3(i)] += 1
}

@(raven_checked)
bounded_count :: proc(n: u32) -> u32 {
    k: u32 = 0
    for k < n {
        spec.bound(8)
        k += 1
    }
    return k
}

@(raven_checked)
stuck :: proc(n: u32) -> u32 {
    k: u32 = 0
    for k < n {
        spec.decreases(n)
        k += 1
    }
    return k
}

@(raven_checked)
neg_measure :: proc(n: i32) -> i32 {
    k: i32 = 0
    for k < 3 {
        spec.decreases(n - k)
        k += 1
    }
    return k
}
