package neg

id :: proc(x: $T) -> T where size_of(T) > 0 {
    return x
}

f :: proc() -> u32 {
    return id(u32(1))
}

// expect: E_GENERIC_WHERE 3:30
