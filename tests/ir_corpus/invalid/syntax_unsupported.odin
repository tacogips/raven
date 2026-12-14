package corpus

f :: proc(x: u8, c: bool) -> u8 {
    y := x if c else 0
    z := "text"
    w: u8 = u8('a')
    when true {
        y = 1
    }
    helper := proc() {}
    return x
}

g :: proc(x: u8) -> u8 {
    switch x {
    case 1:
        break
    case:
        return 0
    }
    return x
}

// expect: E_UNSUPPORTED_SYNTAX 4:10
// expect: E_STRING 5:10
// expect: E_STRING 6:16
// expect: E_WHEN 7:5
// expect: E_PROC_VALUE 10:15
// expect: E_BRANCH 17:9
