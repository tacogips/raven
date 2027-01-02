package neg

f :: proc() -> u32 {
    acc: u32 = 0
    for i in uintptr(0) ..< 4 {
        acc += 1
    }
    return acc
}

// expect: E_PLATFORM_INT 5:14
