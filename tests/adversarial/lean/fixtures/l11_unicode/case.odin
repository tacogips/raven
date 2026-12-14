package fx

// A shadowing local with a non-ASCII name is renamed by appending `_<id>` to
// the already quoted name: `«δ»_2` is not a Lean identifier.
// (c11_unicode is the control: the same names without shadowing.)

schatten :: proc(x: i32) -> i32 {
    δ := x
    if x > 0 {
        δ := x * 2
        return δ + 1
    }
    return δ
}
