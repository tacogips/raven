package neg

f :: proc() -> u32 {
    m: map[u32]u32
    return 0
}

// expect: E_MAP 4:8
