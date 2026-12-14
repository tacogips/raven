package slice_views

import "raven:spec"

// Slice views through the Quint extraction: a mutable slice passed on to a
// callee (whole and as a sub-slice), a callee that writes elements that are
// structs, a call inside an expression whose write-back must be visible to the
// statements after it, and an index write through a sub-slice parameter.

Cell :: struct {
    v:    u16,
    seen: bool,
}

Board :: struct {
    cells: [6]Cell,
    sums:  [3]u32,
}

@(raven_checked)
bump_all :: proc(xs: []u16, by: u16) {
    i: u32 = 0
    for i < u32(len(xs)) {
        spec.decreases(u32(len(xs)) - i)
        spec.bound(6)
        xs[i] += by
        i += 1
    }
}

// passes its own mutable slice on, whole and cut
@(raven_checked)
bump_twice :: proc(xs: []u16, by: u16) {
    bump_all(xs, by)
    if u32(len(xs)) > 1 {
        bump_all(xs[1:], by)
    }
}

@(raven_checked)
mark :: proc(cs: []Cell) -> u32 {
    n: u32 = 0
    i: u32 = 0
    for i < u32(len(cs)) {
        spec.decreases(u32(len(cs)) - i)
        spec.bound(6)
        if !cs[i].seen {
            cs[i].seen = true
            n += 1
        }
        i += 1
    }
    return n
}

// a mutating call in the middle of an expression
@(raven_checked)
mark_then_read :: proc(b: ^Board, lo, hi: u32) -> u32 {
    k := mark(b.cells[lo:hi])
    if b.cells[lo].seen {
        return k * 100 + 1
    }
    return k * 100
}

// the same array cut twice for two different calls, the second sees the first
@(raven_checked)
two_cuts :: proc(b: ^Board, mid: u32) -> u32 {
    a := mark(b.cells[:mid])
    c := mark(b.cells[mid:])
    return a * 10 + c
}
