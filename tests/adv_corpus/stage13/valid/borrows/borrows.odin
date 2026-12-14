package borrows

import "raven:spec"

// Stage 13 positive corpus beyond tests/parity_native/packages/{08,09,10}: pointer parameters (also a pointee that is
// an array), borrows of locals, of nested places and of slice elements, a borrowed state that is a sub-place of the
// caller's state, reborrowing, results of borrowing calls (`x := f(&p)`, `_ = f(&p)`, `if !f(&p)`), scoped borrows
// inside nested loops with `continue`, early returns and sibling / nested live borrows. Genuine Odin: checked by the
// real compiler and compared with the native build.

Cell :: struct {
    v:   u32,
    hot: bool,
}

Row :: struct {
    cells: [3]Cell,
    sum:   u32,
}

Grid :: struct {
    rows:  [2]Row,
    arr:   [4]u32,
    total: u32,
    mark:  u32,
}

@(raven_checked)
add_to :: proc(x: ^u32, d: u32) {
    x^ += d
}

@(raven_checked)
bump_ret :: proc(x: ^u32) -> u32 {
    x^ += 1
    return x^
}

@(raven_checked)
try_add :: proc(x: ^u32, d: u32) -> bool {
    if d > 1000 {
        return false
    }
    x^ += d
    return true
}

@(raven_checked)
rotate3 :: proc(a, b, c: ^u32) {
    t := a^
    a^ = b^
    b^ = c^
    c^ = t
}

// reborrowing a pointer parameter
@(raven_checked)
add_twice :: proc(x: ^u32, d: u32) {
    add_to(x, d)
    add_to(x, d)
}

// The leading ^Cell is the callee's state (here a sub-place of the caller's state); b is an extra exclusive borrow.
@(raven_checked)
swap_cells :: proc(a: ^Cell, b: ^Cell) {
    t := a^
    a^ = b^
    b^ = t
}

@(raven_checked)
cell_inc :: proc(c: ^Cell, d: u32) {
    c.v += d
    c.hot = true
}

@(raven_checked)
poke :: proc(g: ^Grid, r, c, d: u32) {
    cell_inc(&g.rows[r].cells[c], d)
}

@(raven_checked)
two_cells :: proc(g: ^Grid, r, c1, c2: u32) {
    if c1 != c2 {
        swap_cells(&g.rows[r].cells[c1], &g.rows[r].cells[c2])
    }
}

@(raven_checked)
two_rows :: proc(g: ^Grid, r1, r2: u32) {
    if r1 < r2 {
        swap_cells(&g.rows[r1].cells[0], &g.rows[r2].cells[0])
    }
}

@(raven_checked)
two_cells_early :: proc(g: ^Grid, r, c1, c2: u32) -> bool {
    if c1 == c2 {
        return false
    }
    swap_cells(&g.rows[r].cells[c1], &g.rows[r].cells[c2])
    return true
}

@(raven_checked)
rotate_fields :: proc(g: ^Grid) {
    rotate3(&g.rows[0].sum, &g.rows[1].sum, &g.total)
}

@(raven_checked)
fill_arr :: proc(v: u32, a: ^[4]u32) {
    for i in u32(0) ..< 4 {
        a[i] = v + i
    }
}

@(raven_checked)
fill_grid :: proc(g: ^Grid, v: u32) {
    fill_arr(v, &g.arr)
}

// the address of a slice element
@(raven_checked)
inc_all :: proc(xs: []u32) {
    n := u32(len(xs))
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        add_to(&xs[i], 1)
        i += 1
    }
}

@(raven_checked)
half :: proc(g: ^Grid, mid: u32) {
    inc_all(g.arr[:mid])
    inc_all(g.arr[mid:])
}

// scoped borrow with an early return that must keep the earlier write
@(raven_checked)
row_bump :: proc(g: ^Grid, r, c, d: u32) -> bool {
    cell := &g.rows[r].cells[c]
    cell.hot = true
    if d > 1000 {
        return false
    }
    cell.v += d
    g.total += d
    return true
}

// nested loops, a borrow per iteration, `continue` leaving the inner borrow's scope
@(raven_checked)
sweep :: proc(g: ^Grid, limit: u32) -> u32 {
    n: u32 = 0
    for r in u32(0) ..< 2 {
        row := &g.rows[r]
        for c in u32(0) ..< 3 {
            cell := &row.cells[c]
            if cell.v >= limit {
                continue
            }
            cell.v += 1
            n += 1
        }
        row.sum = n
    }
    return n
}

// two live borrows, the second of the first
@(raven_checked)
deep :: proc(g: ^Grid, r, c: u32) {
    row := &g.rows[r]
    cell := &row.cells[c]
    cell.v += 1
    row.sum += 1
    g.total += 1
}

// the last use ended the borrow: the later access of the same place sees the write-back
@(raven_checked)
early_end :: proc(g: ^Grid, i: u32) -> u32 {
    slot := &g.arr[i]
    slot^ = 5
    g.arr[i] += 1
    return g.arr[i]
}

@(raven_checked)
via_borrow :: proc(g: ^Grid, d: u32) -> u32 {
    q := &g.total
    add_to(q, d)
    add_to(q, 1)
    g.mark += 1
    return q^
}

@(raven_checked)
local_demo :: proc(d: u32) -> u32 {
    x: u32 = 1
    y: u32 = 2
    add_to(&x, d)
    add_to(&y, x)
    p := &y
    p^ += 1
    return x + y
}

@(raven_checked)
chain :: proc(g: ^Grid) -> u32 {
    a := bump_ret(&g.mark)
    b: u32 = bump_ret(&g.total)
    _ = bump_ret(&g.mark)
    x: u32 = 0
    x = bump_ret(&g.mark)
    if !try_add(&g.total, 7) {
        return 0
    }
    if try_add(&g.mark, 2000) {
        return 1
    } else if try_add(&g.mark, 3) {
        x += 1
    }
    y := bump_ret(&g.mark)
    return a + b + x + y
}

@(raven_checked)
ret_call :: proc(g: ^Grid) -> u32 {
    return bump_ret(&g.mark)
}

// the call result is the whole condition; the borrowed place is updated whichever way it goes
@(raven_checked)
guarded_add :: proc(g: ^Grid, d: u32) -> u32 {
    if try_add(&g.total, d) {
        g.mark += 1
        return g.total
    }
    return 0
}
