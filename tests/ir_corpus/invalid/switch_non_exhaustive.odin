package corpus

Mode :: enum u8 { A, B, C }

partial :: proc(m: Mode) -> u8 {
    #partial switch m {
    case .A:
        return 1
    case .B:
        return 2
    }
    return 0
}

ints :: proc(n: u8) -> u8 {
    switch n {
    case 0:
        return 1
    case 1:
        return 2
    }
    return 0
}

// expect: E_SWITCH_NON_EXHAUSTIVE 6:14
// expect: E_SWITCH_NON_EXHAUSTIVE 16:5
