package adv_case

// F4: Odin evaluates the values of a struct literal in source order. Struct_Lit lists the fields in declaration
// order and the evaluator follows that order.

Pt :: struct {
    a: u32,
    b: u32,
}

bump :: proc(xs: []u32) -> u32 {
    old := xs[0]
    xs[0] = old + 1
    return old
}

lit_swapped :: proc(xs: []u32) -> Pt {
    return Pt{b = bump(xs), a = xs[0]}
}

lit_local :: proc(xs: []u32) -> u32 {
    p := Pt{b = bump(xs), a = bump(xs)}
    return p.a * 10 + p.b
}

// control: source order equals declaration order
lit_decl :: proc(xs: []u32) -> Pt {
    return Pt{a = xs[0], b = bump(xs)}
}

// control: positional
lit_pos :: proc(xs: []u32) -> Pt {
    return Pt{bump(xs), xs[0]}
}
