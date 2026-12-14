package neg

f :: proc() -> u32 {
    a: [2][]u32
    return 0
}

// expect: E_SLICE_FIELD 4:11
