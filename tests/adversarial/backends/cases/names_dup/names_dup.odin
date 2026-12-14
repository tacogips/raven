package names_dup

// A local that hides another one is renamed NAME_<id> by the Lean emitter
// (la_prepare_proc). The new name is not checked against the remaining locals:
// here the inner `x` (local 3) becomes `x_3`, which the procedure already has.

Pad :: struct {
    a: [2]u32,
}

dup3 :: proc(a: u32) -> u32 {
    x := a + 1
    x_3 := a + 2
    {
        x := a + 100
        x_3 += x
    }
    return x * 1000 + x_3
}
