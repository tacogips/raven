package cli_bound

import "raven:spec"

// No spec.bound in the source: Quint gets its bounds from --quint-bound
// (stamped in the header), Lean translates the loops as written. Inside the
// bound all three must agree; beyond it Quint must say Bound_Exceeded and must
// not return a truncated value.

two_loops :: proc(xs: []u32, n: u32) -> u32 {
    m := u32(len(xs))
    acc: u32 = 0
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        acc += i
        i += 1
    }
    j: u32 = 0
    for j < m {
        spec.decreases(m - j)
        k: u32 = 0
        for k < j {
            spec.decreases(j - k)
            xs[k] = acc + j
            k += 1
        }
        acc += 100
        j += 1
    }
    return acc
}
