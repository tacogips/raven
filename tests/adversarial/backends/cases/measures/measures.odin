package measures

import "raven:spec"

// Measures at the edges: unchanged or increasing on the iteration that leaves
// the loop, negative at entry, exact versus wrapping arithmetic. Native Odin
// ignores the measure, so the two backends are compared with each other, and
// with native wherever the model returns a value.

Pad :: struct {
    a: [2]u32,
}

last_same :: proc(n: u32) -> u32 {
    i: u32 = 0
    done := false
    for !done {
        spec.decreases(n - i)
        spec.bound(8)
        if i == n {
            done = true
        } else {
            i += 1
        }
    }
    return i
}

break_up :: proc(n: u32) -> u32 {
    i := n
    for i > 0 {
        spec.decreases(i)
        spec.bound(8)
        if i == 2 {
            i += 5
            break
        }
        i -= 1
    }
    return i
}

ret_up :: proc(n: u32) -> u32 {
    i := n
    for i > 0 {
        spec.decreases(i)
        spec.bound(8)
        if i == 2 {
            i += 5
            return i
        }
        i -= 1
    }
    return i
}

cont_same :: proc(n: u32) -> u32 {
    i := n
    c: u32 = 0
    for i > 0 {
        spec.decreases(i)
        spec.bound(8)
        c += 1
        if c == 2 {
            continue
        }
        i -= 1
    }
    return c
}

neg_after :: proc(n: i8) -> i32 {
    i := n
    c: i32 = 0
    for i >= 0 {
        spec.decreases(i)
        spec.bound(8)
        c += 1
        i -= 1
    }
    return c
}

neg_entry :: proc(n: i8) -> i32 {
    i := n
    c: i32 = 0
    for i != 3 {
        spec.decreases(i)
        spec.bound(8)
        c += 1
        i += 1
    }
    return c
}

under :: proc(n, k: u32) -> u32 {
    i: u32 = 0
    for i < n {
        spec.decreases(k - i)
        spec.bound(8)
        i += 1
    }
    return i
}

wide :: proc(n: u8) -> u32 {
    i := n
    c: u32 = 0
    for i > 125 {
        spec.decreases(i * 2)
        spec.bound(8)
        i -= 1
        c += 1
    }
    return c
}

rec_same :: proc(n, k: u32) -> u32 {
    spec.decreases(n + k)
    spec.bound(8)
    if n == 0 {
        return k
    }
    if k == 3 {
        return rec_same(n - 1, k + 1)
    }
    return rec_same(n - 1, k)
}

rec_neg :: proc(n: i8) -> i32 {
    spec.decreases(n)
    spec.bound(8)
    if n == 0 || n == -3 {
        return 7
    }
    return rec_neg(n - 1) + 1
}
