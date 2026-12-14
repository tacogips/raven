package loop_static_range

import "raven:spec"

// Stage 11 positive corpus: static-range loops with continue, break, early
// return and invariants. All procedures are total on every [8]u32 input.

N :: u32(8)

@(raven_checked)
count_above :: proc(arr: [N]u32, thresh: u32) -> u32 {
    count: u32 = 0
    for i in u32(0) ..< N {
        spec.invariant(count <= i)
        if arr[i] > thresh {
            count += 1
        }
    }
    return count
}

// Index of the first element greater than thresh, or N when none.
@(raven_checked)
first_gt :: proc(arr: [N]u32, thresh: u32) -> u32 {
    for i in u32(0) ..< N {
        if arr[i] > thresh {
            return i
        }
    }
    return N
}

// Sum of the non-zero elements before the first element equal to stop.
@(raven_checked)
sum_until :: proc(arr: [N]u32, stop: u32) -> u64 {
    acc: u64 = 0
    for i in u32(0) ..< N {
        spec.invariant(acc <= u64(i) * u64(max(u32)))
        if arr[i] == stop {
            break
        }
        if arr[i] == 0 {
            continue
        }
        acc += u64(arr[i])
    }
    return acc
}
