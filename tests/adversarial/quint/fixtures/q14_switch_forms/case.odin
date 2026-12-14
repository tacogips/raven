package fx

// Switch forms: ranges, a default that is not last, a condition switch, a
// switch with an init statement and a switch on bool.
ranges :: proc(a: i8) -> i8 {
    switch a {
    case -128 ..= -1:
        return -1
    case 0:
        return 0
    case 1 ..< 100:
        return 1
    case:
        return 2
    }
    return 3
}

default_first :: proc(a: u8) -> u8 {
    r: u8 = 9
    switch a {
    case:
        r = 1
    case 3, 4:
        r = 2
    case 5:
        r = 3
    }
    return r
}

cond_switch :: proc(a, b: i32) -> i32 {
    switch {
    case a > b:
        return 1
    case a == b:
        return 2
    }
    return 3
}

init_switch :: proc(a: u8) -> u8 {
    switch t := a + 1; t {
    case 0:
        return 100
    case 1:
        return t
    }
    return 7
}

bool_switch :: proc(a: bool) -> u8 {
    switch a {
    case true:
        return 1
    case false:
        return 2
    }
    return 3
}
