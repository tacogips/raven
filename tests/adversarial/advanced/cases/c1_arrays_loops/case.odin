package adv_case

import "raven:spec"

// C1: arrays, slices, loops (stages 10 and 11) that must agree with native Odin.

Color :: enum u8 {
    Red,
    Green,
    Blue,
}

Cell :: struct {
    v:  i16,
    on: bool,
}

Grid :: struct {
    cells: [2][3]Cell,
    tags:  [3]Color,
    total: i32,
}

grid_set :: proc(g: ^Grid, r, c: u32, v: i16) {
    g.cells[r][c].v += v
    g.cells[r][c].on = !g.cells[r][c].on
    g.total += i32(v)
}

copy_sem :: proc(a: [4]u32) -> u32 {
    b := a
    b[0] = 99
    c := b
    c[1] = 77
    return a[0] + b[0] * 10 + b[1] * 100 + c[1] * 1000
}

par :: proc(a: [4]u32, i0: u32) -> [4]u32 {
    arr := a
    i := i0
    i, arr[i] = 3, 50
    arr[0], arr[arr[0]] = 2, 60
    arr[2], arr[3] = arr[3], arr[2]
    return arr
}

hoist :: proc(a: [4]u32) -> [4]u32 {
    arr := a
    arr[arr[0]] += 5
    arr[arr[1] & 3] *= 2
    return arr
}

count_loop :: proc(xs: []u32, lim: u32) -> u32 {
    n := u32(len(xs))
    i: u32 = 0
    c: u32 = 0
    for i < n {
        spec.decreases(n - i)
        i += 1
        if xs[i - 1] == 0 {
            continue
        }
        if xs[i - 1] > lim {
            break
        }
        c += xs[i - 1]
    }
    return c * 10 + i
}

nested :: proc(a: [3]u8) -> u32 {
    acc: u32 = 0
    for i in u8(0) ..< 3 {
        for j in u8(0) ..< a[i] {
            if j == 2 {
                continue
            }
            if j == 4 {
                break
            }
            acc += u32(i) * 10 + u32(j)
        }
    }
    return acc
}

sw :: proc(tags: [3]Color) -> u32 {
    acc: u32 = 0
    for i in u32(0) ..< 3 {
        switch tags[i] {
        case .Red:
            continue
        case .Green:
            acc += 1
        case .Blue:
            acc += 10
        }
        acc += 100
    }
    return acc
}

first_gt :: proc(xs: []u32, t: u32) -> u32 {
    for i in u32(0) ..< u32(len(xs)) {
        if xs[i] > t {
            return i
        }
    }
    return u32(len(xs))
}

clampw :: proc(xs: []u32, cap: u32) {
    for i in u32(0) ..< u32(len(xs)) {
        if xs[i] > cap {
            xs[i] = cap
        }
    }
}

win :: proc(a: [6]u32, lo, hi: u32) -> [6]u32 {
    arr := a
    clampw(arr[lo:hi], 5)
    arr[5] = u32(len(arr[lo:hi][1:]))
    return arr
}

get :: proc(a: [4]u32, i: i8) -> u32 {
    return a[i]
}

wrap_range :: proc(lo: u8) -> u32 {
    c: u32 = 0
    for i in lo ..< 255 {
        c += u32(i)
    }
    return c
}
