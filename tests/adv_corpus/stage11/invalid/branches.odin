package corpus

import "raven:spec"

labeled_break :: proc(n: u32) -> u32 {
    k: u32 = 0
    outer: for i in u32(0) ..< 3 {
        for j in u32(0) ..< 3 {
            if j == 1 {
                break outer
            }
            k += 1
        }
    }
    return k
}

labeled_continue :: proc(n: u32) -> u32 {
    k: u32 = 0
    outer: for k < n {
        spec.decreases(n - k)
        k += 1
        for j in u32(0) ..< 3 {
            continue outer
        }
    }
    return k
}

break_in_switch :: proc(n: u32) -> u32 {
    k: u32 = 0
    for i in u32(0) ..< 3 {
        switch i {
        case 1:
            break
        case:
            k += 1
        }
    }
    return k
}

through :: proc(n: u32) -> u32 {
    switch n {
    case 1:
        fallthrough
    case:
        return 0
    }
    return 1
}

// odin-check: ok
// expect: E_BRANCH_LABEL 10:17
// expect: E_BRANCH_LABEL 24:13
// expect: E_BRANCH 35:13
// expect: E_BRANCH 46:9
