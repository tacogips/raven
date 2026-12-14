package function

// The default namespace of package `function` is `Function`, a namespace of
// Lean's core library. `Function.const` and `Function.comp` already exist.

const :: proc(a: i32, b: i32) -> i32 {
    return a - b
}

comp :: proc(a: i32) -> i32 {
    return const(a, 1) * 2
}
