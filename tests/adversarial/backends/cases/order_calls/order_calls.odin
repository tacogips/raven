package order_calls

// Calls that write through a slice in the middle of an expression, an assignment or a condition;
// reads of a place after its scoped borrow ended; continue in a switch; exits from a loop with a live borrow;
// multiple assignment.

import "raven:spec"

Big :: struct {
    a: [8]u64,
    n: u64,
}

Ctr :: struct {
    n:   u32,
    log: [4]u32,
}

Slot :: struct {
    hits:   u32,
    active: bool,
}

Table :: struct {
    slots: [4]Slot,
    total: u32,
}

fill :: proc(xs: []u64, src: [8]u64) -> u64 {
    xs[0] = 1000
    xs[7] = 2000
    return src[0] + src[7]
}



peek :: proc(xs: []u64, whole: Big) -> u64 {
    xs[1] = 555
    return whole.a[1] + whole.n
}


poke2 :: proc(k: u64, s: ^Big, old: Big) -> u64 {
    s.n = k
    return old.n
}



sum_ptr :: proc(xs: []u64, #by_ptr src: Big) -> u64 {
    xs[2] = 9
    return src.a[2]
}



inc :: proc(xs: []u32) -> u32 {
    xs[0] += 1
    return xs[0]
}

pair :: proc(a, b: u32) -> u32 {
    return a * 10 + b
}

left_read :: proc(c: ^Ctr) -> u32 {
    return c.log[0] * 10 + inc(c.log[:])
}

right_read :: proc(c: ^Ctr) -> u32 {
    return inc(c.log[:]) * 10 + c.log[0]
}

twice :: proc(c: ^Ctr) -> u32 {
    return inc(c.log[:]) * 10 + inc(c.log[:])
}

arg_after :: proc(c: ^Ctr) -> u32 {
    return pair(inc(c.log[:]), c.log[0])
}

arg_before :: proc(c: ^Ctr) -> u32 {
    return pair(c.log[0], inc(c.log[:]))
}

idx_then_val :: proc(c: ^Ctr) {
    c.log[c.log[0]] = inc(c.log[:])
}

val_then_idx :: proc(c: ^Ctr) {
    c.log[inc(c.log[:])] = c.log[0]
}

compound :: proc(c: ^Ctr) {
    c.log[0] += inc(c.log[:])
}

compound_other :: proc(c: ^Ctr) {
    c.n += inc(c.log[:]) + c.log[0]
}

cond_call :: proc(c: ^Ctr) -> u32 {
    if inc(c.log[:]) > 1 && c.log[0] > 1 {
        return c.log[0]
    }
    return 100 + c.log[0]
}

grow :: proc(c: ^Ctr) {
    c.n += 1
}




read_parent :: proc(t: ^Table, i: u32) -> u32 {
    s := &t.slots[i]
    s.hits += 1
    return t.slots[i].hits
}

read_whole :: proc(t: ^Table, i: u32) -> u32 {
    s := &t.slots[i]
    s.hits += 1
    c := t^
    return c.slots[i].hits
}








cont_switch :: proc(xs: [4]u8) -> u32 {
    n: u32 = 0
    for i in u32(0) ..< 4 {
        switch xs[i] {
        case 1:
            n += 3
        case 2, 5:
            continue
        case:
            n += 10
        }
        n += 1
    }
    return n
}

ret_borrow_loop :: proc(t: ^Table, lim: u32) -> u32 {
    for i in u32(0) ..< 4 {
        s := &t.slots[i]
        s.hits += 1
        if s.hits > lim {
            return i
        }
        if s.active {
            continue
        }
        s.active = true
        if s.hits == 3 {
            break
        }
    }
    t.total += 1
    return 99
}

swap_u32 :: proc(a, b: ^u32) {
    a^, b^ = b^, a^
}


multi :: proc(c: ^Ctr, i, j: u32) {
    c.log[i], c.log[j] = c.log[j], c.log[i]
}

multi2 :: proc(c: ^Ctr, i: u32) {
    c.n, c.log[c.n] = i, 77
}
