package neg

f :: proc() -> u32 {
    acc: u32 = 0
    outer: for i in u32(0) ..< 4 {
        for j in u32(0) ..< 4 {
            if j == 2 {
                break outer
            }
            acc += j
        }
    }
    return acc
}

// expect: E_BRANCH_LABEL 8:17
