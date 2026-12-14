package loops_flow

import "raven:spec"

// Control flow through the Quint extraction: nested loops, break, continue,
// early return from a loop, post statements, a measure that is checked, and
// short-circuit operators that guard a faulting operand.

Acc :: struct {
    hits:  u32,
    total: u64,
    log:   [4]u8,
}

// continue still runs the post statement; break skips it.
@(raven_checked)
skip_and_stop :: proc(xs: [6]u32, skip, stop: u32) -> u32 {
    acc: u32 = 0
    i: u32 = 0
    for i < 6 {
        spec.decreases(6 - i)
        spec.bound(6)
        spec.invariant(acc >= 0)
        i += 1
        if xs[i - 1] == skip {
            continue
        }
        if xs[i - 1] == stop {
            break
        }
        acc += xs[i - 1]
    }
    return acc
}

// A return inside the inner loop leaves both loops; the outer measure is not
// checked after it.
@(raven_checked)
find_pair :: proc(a: [3]u8, b: [3]u8, want: u8) -> u32 {
    for i in u32(0) ..< 3 {
        for j in u32(0) ..< 3 {
            if a[i] + b[j] == want {
                return i * 10 + j
            }
        }
    }
    return 99
}

// The state is updated in a loop with a fault (overflow of u8) possible in the
// middle of the iterations: nothing of it may survive.
@(raven_checked)
fill :: proc(s: ^Acc, step: u8) {
    v: u8 = 0
    for i in u32(0) ..< 4 {
        s.log[i] = v
        v += step
        s.hits += 1
    }
    s.total += u64(v)
}

// The right operand faults (index out of range) but is only reached when the
// left one holds.
@(raven_checked)
guarded :: proc(xs: [4]u32, i: u32) -> bool {
    return i < 4 && xs[i] > 7
}

@(raven_checked)
either :: proc(xs: [4]u32, i: u32) -> bool {
    return i >= 4 || xs[i] > 7
}

// A measure that does not decrease for step == 0 and that stays positive.
@(raven_checked)
count_down :: proc(n, step: u32) -> u32 {
    k: u32 = 0
    m := n
    for m > 0 {
        spec.decreases(m)
        spec.bound(40)
        if m < step {
            m = 0
        } else {
            m -= step
        }
        k += 1
    }
    return k
}
