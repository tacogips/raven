package eval_order

// Operand, argument and assignment evaluation order around a call that
// mutates the state both sides read.

Ctr :: struct {
    n:   u32,
    log: [4]u32,
}

bump :: proc(c: ^Ctr) -> u32 {
    c.n += 1
    return c.n
}

pair :: proc(a, b: u32) -> u32 {
    return a * 10 + b
}

left_read :: proc(c: ^Ctr) -> u32 {
    return c.n * 10 + bump(c)
}

right_read :: proc(c: ^Ctr) -> u32 {
    return bump(c) * 10 + c.n
}

twice :: proc(c: ^Ctr) -> u32 {
    return bump(c) * 10 + bump(c)
}

arg_after :: proc(c: ^Ctr) -> u32 {
    return pair(bump(c), c.n)
}

arg_before :: proc(c: ^Ctr) -> u32 {
    return pair(c.n, bump(c))
}

idx_then_val :: proc(c: ^Ctr) {
    c.log[c.n] = bump(c)
}

val_then_idx :: proc(c: ^Ctr) {
    c.log[bump(c)] = c.n
}

compound :: proc(c: ^Ctr) {
    c.log[c.n] += bump(c)
}

local_read :: proc(c: ^Ctr) -> u32 {
    x := c.n
    y := bump(c)
    return x * 100 + y * 10 + c.n
}
