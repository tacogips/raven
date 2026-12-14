package fx

// Same renaming as l04_local_rename, but the captured name is a local: Lean
// refuses to shadow a `let mut` variable, so the extraction does not compile.

shadow :: proc(x: i32) -> i32 {
    a := x
    a_3 := x + 1
    if x > 0 {
        a := x * 2
        a_3 = a + 50
    }
    return a + a_3
}
