package fx

// The namespace is `Fx`. A local or parameter named `Fx` turns the qualified
// call `Fx.base` into a field access on that local.

S :: struct {
    base: i32,
    top:  i32,
}

base :: proc() -> i32 {
    return 1000
}

top :: proc() -> i32 {
    return 2000
}

by_param :: proc(Fx: S) -> i32 {
    return base() + Fx.top
}

by_local :: proc(x: i32) -> i32 {
    Fx := S{x, x + 1}
    return top() + Fx.base
}

// control: another name
plain :: proc(v: S) -> i32 {
    return base() + v.top
}
