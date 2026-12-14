package fx

// Lower-case type names (renamed to T_<name>) and members, used as a state.
mode :: enum u8 {
    off,
    on,
}

pair :: struct {
    first:  mode,
    second: u8,
}

flip :: proc(p: pair) -> pair {
    if p.first == .off {
        return pair{first = .on, second = p.second}
    }
    return pair{first = .off, second = p.second + 1}
}

toggle :: proc(p: ^pair) -> mode {
    p^ = flip(p^)
    return p.first
}
