package neg

f :: proc() -> u32 {
    for {
        break
    }
    return 0
}

// expect: E_LOOP_UNBOUNDED 4:5
