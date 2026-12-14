package corpus

fact :: proc(n: u32) -> u32 {
    if n == 0 {
        return 1
    }
    return n * fact(n - 1)
}

ping :: proc(n: u32) -> u32 {
    return pong(n)
}

pong :: proc(n: u32) -> u32 {
    return ping(n)
}

// expect: E_RECURSION 7:16
// expect: E_RECURSION 15:12
