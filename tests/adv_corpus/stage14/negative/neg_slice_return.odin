package neg

f :: proc(xs: []u32) -> []u32 {
    return xs
}

// expect: E_SLICE_ESCAPE 3:25
