package val

// `val` is an ordinary Odin package name and a Quint keyword. The module name
// defaults to the package name.
twice :: proc(a: u8) -> u8 {
    return a + a
}
