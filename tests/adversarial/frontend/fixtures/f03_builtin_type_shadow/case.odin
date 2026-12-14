package fx

// Legal Odin: a package-level declaration shadows the universe-scope name.
i32 :: i64
u8 :: u16

add :: proc(a: i32, b: i32) -> i32 {
    return a + b
}

narrow :: proc(x: u32) -> u32 {
    return u32(u8(x))
}

// Positive control: untouched builtin names.
add16 :: proc(a: i16, b: i16) -> i16 {
    return a + b
}
