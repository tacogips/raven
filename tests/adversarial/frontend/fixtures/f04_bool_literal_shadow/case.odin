package fx

// Legal Odin: `true` and `false` are ordinary universe-scope identifiers.
true :: false

yes :: proc() -> bool {
    return true
}

pick :: proc(false: bool, x: u8) -> u8 {
    if false {
        return x
    }
    return 0
}

// Positive control.
is_pos :: proc(x: i8) -> bool {
    return x > 0
}
