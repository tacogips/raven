package switch_break

// In Odin a `break` inside a `switch` leaves the switch, not the enclosing loop.

Kind :: enum u8 {
    A,
    B,
    C,
}

count :: proc(xs: [4]u8) -> u32 {
    n: u32 = 0
    for i in u32(0) ..< 4 {
        switch xs[i] {
        case 1:
            break
        case 2:
            continue
        case:
            n += 10
        }
        n += 1
    }
    return n
}

count_kind :: proc(ks: [3]Kind) -> u32 {
    n: u32 = 0
    for i in u32(0) ..< 3 {
        switch ks[i] {
        case .A:
            if n > 0 {
                break
            }
            n += 5
        case .B:
            n += 100
        case .C:
            continue
        }
        n += 1
    }
    return n
}
