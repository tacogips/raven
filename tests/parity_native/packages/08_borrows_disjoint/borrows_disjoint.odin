package borrows_disjoint

import "raven:spec"

// Stage 13 positive corpus: disjoint multi-borrow call sites, read-only
// by-pointer parameters, guarded dynamic index disjointness and syntactic
// slice splits.

Pair_Arr :: struct {
    arr: [4]u32,
    a:   u32,
    b:   u32,
}

@(raven_checked)
swap_u32 :: proc(a, b: ^u32) {
    a^, b^ = b^, a^
}

@(raven_checked)
checksum :: proc(#by_ptr s: Pair_Arr) -> u64 {
    acc: u64 = u64(s.a) + u64(s.b)
    for i in u32(0) ..< 4 {
        acc += u64(s.arr[i])
    }
    return acc
}

// Distinct fields.
@(raven_checked)
swap_fields :: proc(s: ^Pair_Arr) {
    swap_u32(&s.a, &s.b)
}

// Dynamic indices, disjoint under the dominating i != j guard.
@(raven_checked)
swap_guarded :: proc(s: ^Pair_Arr, i, j: u32) -> bool {
    if i != j {
        swap_u32(&s.arr[i], &s.arr[j])
        return true
    }
    return false
}

@(raven_checked)
accumulate :: proc(dst, src: []u32) {
    n := u32(len(dst))
    m := u32(len(src))
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        if i < m {
            dst[i] += src[i]
        }
        i += 1
    }
}

// arr[:mid] and arr[mid:] are a syntactic split.
@(raven_checked)
add_halves :: proc(s: ^Pair_Arr, mid: u32) {
    accumulate(s.arr[:mid], s.arr[mid:])
}
