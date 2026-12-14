package corpus

f :: proc(n: u8) -> u8 {
    total: u8 = 0
    for i: u8 = 0; i < n; i += 1 {
        total += i
    }
    for x in 0 ..< 3 {
        total += 1
    }
    for total < 5 {
        total += 1
    }
    return total
}

// expect: E_LOOP 5:5
// expect: E_LOOP 8:5
// expect: E_LOOP 11:5
