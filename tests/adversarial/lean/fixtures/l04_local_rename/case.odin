package fx

// A shadowing local is renamed to `<name>_<id>` without checking that the new
// name is free. In `capture` the inner `a` has id 3 and becomes `a_3`, the name
// of the second parameter: the inner block then reads `a_3 + a_3`.

capture :: proc(x: i32, a_3: i32) -> i32 {
    a := x
    if x > 0 {
        a := x * 2
        return a + a_3
    }
    return a + a_3
}

// control: same shape, the parameter has another name
plain :: proc(x: i32, b: i32) -> i32 {
    a := x
    if x > 0 {
        a := x * 2
        return a + b
    }
    return a + b
}
