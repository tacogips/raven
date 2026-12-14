package corpus

identity :: proc(x: $T) -> T {
    return x
}

// expect: E_POLYMORPHIC 3:21
