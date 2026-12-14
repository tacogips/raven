package corpus

// bool values, short-circuit operators, comparison chains, if / else if / else.

in_range :: proc(x, lo, hi: i16) -> bool {
    return x >= lo && x <= hi
}

differs :: proc(a, b: bool) -> bool {
    return a != b
}

majority :: proc(a, b, c: bool) -> bool {
    return (a && b) || (b && c) || (a && c)
}

negate :: proc(a: bool) -> bool {
    return !a
}

pick :: proc(c: bool, a, b: u8) -> u8 {
    if c {
        return a
    } else {
        return b
    }
}

grade :: proc(score: u8) -> u8 {
    if score >= 90 {
        return 4
    } else if score >= 75 {
        return 3
    } else if score >= 50 {
        return 2
    }
    return 0
}

guarded_div :: proc(a, b: u16) -> bool {
    return b != 0 && a / b >= 2
}
