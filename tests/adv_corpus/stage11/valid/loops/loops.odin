package loops

import "raven:spec"

// Stage 11 positive corpus beyond tests/parity_native: nested loops with
// break/continue, loops that write through slices and into a ^State, a
// recursive state update, and recursion over arrays. Genuine Odin: checked by
// the real compiler and compared with the native build by the unit tests.

Acc :: struct {
    total: u32,
    hist:  [4]u8,
}

// break leaves only the inner loop; return leaves everything.
// Index r*3+c of the first element equal to want, or 9.
@(raven_checked)
nested_find :: proc(m: [3][3]u32, want: u32) -> u32 {
    for r in u32(0) ..< 3 {
        for c in u32(0) ..< 3 {
            if m[r][c] == want {
                return r * 3 + c
            }
            if m[r][c] > want {
                break
            }
        }
    }
    return 9
}

// continue in a range loop still runs the index step.
@(raven_checked)
sum_odd :: proc(n: u32) -> u32 {
    acc: u32 = 0
    for i in u32(0) ..< n {
        if i % 2 == 0 {
            continue
        }
        acc += i
    }
    return acc
}

// The same loop with an explicit bound: more than 16 trips is Bound_Exceeded.
@(raven_checked)
sum_odd_capped :: proc(n: u32) -> u32 {
    acc: u32 = 0
    for i in u32(0) ..< n {
        spec.bound(16)
        if i % 2 == 0 {
            continue
        }
        acc += i
    }
    return acc
}

// A while loop that decrements before `continue`.
@(raven_checked)
count_skip :: proc(n: u32) -> u32 {
    k := n
    steps: u32 = 0
    for k > 0 {
        spec.decreases(k)
        k -= 1
        if k % 3 == 0 {
            continue
        }
        steps += 1
    }
    return steps
}

// Writes through the slice parameter inside a loop.
@(raven_checked)
fill_prefix :: proc(xs: []u32, n: u32, v: u32) {
    i: u32 = 0
    for i < n && i < u32(len(xs)) {
        spec.decreases(n - i)
        xs[i] = v + i
        i += 1
    }
}

// A loop in a state update: array writes, break and early return.
@(raven_checked)
acc_add_run :: proc(a: ^Acc, k: u32) -> bool {
    for j in u32(0) ..< 4 {
        if a.hist[j] == 255 {
            return false
        }
        a.hist[j] += 1
        a.total += k
        if a.hist[j] > 3 {
            break
        }
    }
    return true
}

// Recursive state update.
@(raven_checked)
tally :: proc(a: ^Acc, n: u32) {
    spec.decreases(n)
    spec.bound(6)
    if n == 0 {
        return
    }
    a.total += 1
    tally(a, n - 1)
}

// Recursion over an array; `4 - i` is a negative measure for i > 4.
@(raven_checked)
sum_from :: proc(xs: [4]u32, i: u32) -> u32 {
    spec.decreases(4 - i)
    spec.bound(5)
    if i >= 4 {
        return 0
    }
    return xs[i] + sum_from(xs, i + 1)
}
