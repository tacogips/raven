package loop_while_decreases

import "raven:spec"

// Stage 11 positive corpus: dynamic loops with decreases + bound.

// Binary search over a sorted [8]u32; returns the index or 8 when absent.
@(raven_checked)
bsearch_u32 :: proc(arr: [8]u32, target: u32) -> u32 {
    lo: u32 = 0
    hi: u32 = 8
    for lo < hi {
        spec.invariant(lo <= hi && hi <= 8)
        spec.decreases(hi - lo)
        spec.bound(10)
        mid := lo + (hi - lo) / 2
        if arr[mid] == target {
            return mid
        }
        if arr[mid] < target {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return 8
}

// Same search with a deliberately tight bound: absent targets need 4 trips.
@(raven_checked)
bsearch_tight_bound :: proc(arr: [8]u32, target: u32) -> u32 {
    lo: u32 = 0
    hi: u32 = 8
    for lo < hi {
        spec.decreases(hi - lo)
        spec.bound(2)
        mid := lo + (hi - lo) / 2
        if arr[mid] == target {
            return mid
        }
        if arr[mid] < target {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return 8
}

// Sum of arr[0], arr[step], arr[2*step], ... step == 0 never terminates
// natively and is a Measure_Not_Decreasing fault in the extracted models.
@(raven_checked)
strided_sum :: proc(arr: [8]u32, step: u32) -> u64 {
    acc: u64 = 0
    i: u32 = 0
    for i < 8 {
        spec.invariant(i < 8)
        spec.decreases(8 - i)
        spec.bound(8)
        acc += u64(arr[i])
        i += step
    }
    return acc
}
