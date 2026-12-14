package fx

// Positive control: early returns at every nesting depth, shadowing, enum and
// integer switches (default in the middle, negative labels, several values per
// case), enum ordering and conversions.

Op :: enum u8 {
    Add,
    Sub,
    Neg  = 7,
    Halt = 200,
}

classify :: proc(a: i32) -> i32 {
    x := a
    if x < 0 {
        x := -x
        if x > 100 {
            return 1000 + x
        }
        x += 1
    } else if x == 0 {
        return -1
    } else {
        y := x * 2
        x = y
    }
    return x
}

early :: proc(a, b: i32) -> i32 {
    r: i32 = 1
    if a > 0 {
        if b > 0 {
            return 10
        }
        r = 2
    }
    switch a {
    case -1:
        return 20
    case:
        r += 1000
    case 0, 5:
        if b == 0 {
            return 30
        }
        r += 100
    }
    if b < 0 {
        r = r * 3
        return r
    }
    r = r + 7
    return r
}

op_apply :: proc(op: Op, a, b: i32) -> i32 {
    switch op {
    case .Add:
        return a + b
    case .Sub:
        return a - b
    case .Neg:
        return -a
    case .Halt:
    }
    return 0
}

op_rank :: proc(a, b: Op) -> bool {
    return u8(a) < u8(b) || u8(b) >= 200 && a != b
}

op_code :: proc(op: Op) -> i8 {
    return i8(op)
}

next_op :: proc(op: Op) -> Op {
    r: Op
    switch op {
    case .Add:
        r = .Sub
    case .Sub:
        r = .Neg
    case .Neg, .Halt:
        r = .Halt
    }
    return r
}

edges :: proc(a: i8) -> i8 {
    switch a {
    case -128:
        return 1
    case -1:
        return 2
    case 127:
        return 3
    case:
    }
    return 0
}

deep :: proc(a, b, c: bool, n: u8) -> u8 {
    r := n
    {
        r := r + 1
        if a {
            if b {
                if c {
                    return r
                }
                r += 10
            } else {
                return r + 100
            }
            r += 20
        }
        if !a && (b || c) {
            return r + 50
        }
    }
    return r
}

nested_switch :: proc(op: Op, k: u8) -> u8 {
    r: u8 = 0
    switch op {
    case .Add, .Sub:
        switch k {
        case 0:
            return 1
        case 1:
            r = 2
        case:
            if op == .Sub {
                return 3
            }
            r = 4
        }
        r += 10
    case .Neg:
        r = 5
    case .Halt:
        return 6
    }
    return r + 100
}

guard_chain :: proc(a, b: i32) -> bool {
    return b != 0 && a / b > 1 || b == 0 && a > 0
}
