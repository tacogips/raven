package corpus

f :: proc(n: u8) -> u8 {
    switch n {
    case 1:
        return 1
    case 1:
        return 2
    case:
        return 0
    }
}

// Odin itself rejects duplicate cases; the IR frontend must too.
// odin-check: fails
// expect: E_SWITCH_DUPLICATE 7:10
