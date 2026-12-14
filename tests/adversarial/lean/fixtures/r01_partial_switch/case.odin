package fx

// A switch whose cases all return but that does not cover every value is not
// an always-returning statement: the statements after it run for the other values.

Mode :: enum u8 {
    Off,
    On,
    Auto,
}

S :: struct {
    a: i32,
    b: i32,
}

// integer subject, no default
after_int :: proc(x: i32) -> i32 {
    r := x
    if x > 0 {
        switch x {
        case 1:
            return 100
        }
        r = 9
    }
    return r
}

// enum subject, #partial, no default
after_enum :: proc(m: Mode, x: i32) -> i32 {
    r := x
    if x > 0 {
        #partial switch m {
        case .On:
            return 100
        }
        r = 9
    }
    return r
}

// state update: the write after the switch is part of the transition
after_state :: proc(s: ^S, x: i32) {
    if x > 0 {
        switch x {
        case 1:
            return
        }
        s.a = 9
    }
    s.b = 1
}

// control: the same shape with a default case
with_default :: proc(x: i32) -> i32 {
    r := x
    if x > 0 {
        switch x {
        case 1:
            return 100
        case:
            r = 5
        }
        r += 9
    }
    return r
}

// top level variants: the tail is the only way to produce a result
top_int :: proc(x: i32) -> i32 {
    switch x {
    case 1:
        return 100
    }
    return 7
}

top_state :: proc(s: ^S, x: i32) {
    switch x {
    case 1:
        return
    }
    s.a = 9
}
