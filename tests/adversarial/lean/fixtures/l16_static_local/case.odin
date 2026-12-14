package fx

// `@(static)` gives a local the lifetime of a global: the value survives the
// call. Global variables are rejected (E_GLOBAL_VAR); this is the same hidden
// state inside a procedure.

next_id :: proc(a: i32) -> i32 {
    @(static) calls: i32
    calls += 1
    return a + calls
}

// control: an ordinary local
plain :: proc(a: i32) -> i32 {
    calls: i32
    calls += 1
    return a + calls
}
