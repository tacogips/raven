package neg

f :: proc(n: u32) -> u32 {
    x := n
    for x > 0 {
        x -= 1
    }
    return x
}

// expect: E_LOOP_NO_TERMINATION 5:5
