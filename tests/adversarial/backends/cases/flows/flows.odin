package flows

import "raven:spec"

// Control flow combined with write-back: early exits from loops that wrote
// through slices and borrows, recursion with a state and an out parameter,
// nested measured loops, invariants and measures that fail.

Slot :: struct {
    hits:   u32,
    active: bool,
}

Table :: struct {
    slots: [4]Slot,
    total: u32,
}

find_set :: proc(xs: []u32, want: u32) -> u32 {
    n := u32(len(xs))
    for i in u32(0) ..< n {
        spec.bound(6)
        if xs[i] == want {
            xs[i] = 0
            return i
        }
        xs[i] = want
    }
    return n
}

merge :: proc(t: ^Table, dst: []u32, src: []u32, cnt: ^u32) -> bool {
    n := u32(len(dst))
    m := u32(len(src))
    c: u32 = 0
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        spec.bound(6)
        if i >= m {
            break
        }
        if src[i] == 0 {
            i += 1
            continue
        }
        dst[i] = src[i] + t.total
        t.total += 1
        c += 1
        i += 1
    }
    cnt^ = c
    return i == n
}

count_rec :: proc(t: ^Table, xs: []u32, n: u32) -> u32 {
    spec.decreases(n)
    spec.bound(6)
    if n == 0 {
        return 0
    }
    xs[n - 1] = t.total
    t.total += n
    r := count_rec(t, xs, n - 1)
    return r + 1
}

inv_loop :: proc(n: i8) -> i32 {
    acc: i32 = 0
    i := n
    for i != 0 {
        spec.invariant(acc < 10)
        spec.decreases(i)
        spec.bound(8)
        acc += i32(i)
        i -= 1
    }
    return acc
}

tri :: proc(t: ^Table, n: u32) -> u32 {
    c: u32 = 0
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        spec.bound(5)
        j: u32 = 0
        for j < i {
            spec.decreases(i - j)
            spec.bound(3)
            if j == 2 {
                break
            }
            t.slots[j].hits += 1
            c += 1
            j += 1
        }
        i += 1
    }
    return c
}

grid_find :: proc(xs: []u32, rows, cols, want: u32) -> u32 {
    for r in u32(0) ..< rows {
        spec.bound(3)
        for c in u32(0) ..< cols {
            spec.bound(3)
            if xs[r * cols + c] == want {
                xs[r * cols + c] = 0
                return r * 10 + c
            }
        }
    }
    return 99
}

swap :: proc(a, b: ^Slot) {
    a^, b^ = b^, a^
}

swap_slots :: proc(t: ^Table, i, j: u32) {
    if i != j {
        swap(&t.slots[i], &t.slots[j])
    }
}

add_to :: proc(dst: ^u32, v: u32) {
    dst^ = dst^ + v
}

use_add :: proc(t: ^Table, i: u32) {
    add_to(&t.total, t.slots[i].hits)
    add_to(&t.slots[i].hits, t.total)
}

score :: proc(#by_ptr t: Table, i: u32) -> u32 {
    return t.slots[i].hits * 2 + t.total
}

use_score :: proc(t: ^Table, i: u32) -> u32 {
    s := score(t^, i)
    t.total = s
    return score(t^, 0)
}
