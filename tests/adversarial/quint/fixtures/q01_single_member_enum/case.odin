package fx

// An enum with exactly one member. Quint reads `type Only = Only_A` as a type
// alias, not as a sum type with one constructor.
Only :: enum u8 {
    A,
}

pick :: proc(x: u8) -> Only {
    return .A
}

same :: proc(a: Only) -> bool {
    return a == .A
}
