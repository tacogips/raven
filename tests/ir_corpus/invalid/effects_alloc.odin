package corpus

f :: proc(x: u8) -> u8 {
    _ = new(u8)
    _ = make([]u8, 4)
    return x
}

// expect: E_HEAP_ALLOC 4:9
// expect: E_HEAP_ALLOC 5:9
