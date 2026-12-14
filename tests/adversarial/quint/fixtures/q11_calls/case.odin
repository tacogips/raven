package fx

// Call forms: default parameter values and named arguments in another order.
sub :: proc(a: i32, b: i32 = 10) -> i32 {
    return a - b
}

use_default :: proc(a: i32) -> i32 {
    return sub(a)
}

use_named :: proc(a, b: i32) -> i32 {
    return sub(b = a, a = b)
}

use_plain :: proc(a, b: i32) -> i32 {
    return sub(a, b)
}
