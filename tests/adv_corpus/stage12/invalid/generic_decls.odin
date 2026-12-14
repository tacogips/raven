package corpus

// Generic declarations outside the supported fragment: where clauses, specialization and
// compile-time parameters that are not a type or a fixed-width integer. Each one is valid Odin.
// expect: E_GENERIC_WHERE 11:42
// expect: E_GENERIC_SPEC 15:23
// expect: E_GENERIC_WHERE 19:38
// expect: E_GENERIC_SPEC 23:27
// expect: E_GENERIC_SPEC 27:25

Where_Struct :: struct($T: typeid) where size_of(T) > 0 {
    x: T,
}

Spec_Proc :: proc(xs: $T/[]$E) -> u32 {
    return 0
}

Where_Proc :: proc(x: $T) -> T where size_of(T) > 0 {
    return x
}

Typeid_Spec :: struct($T: typeid/u32) {
    x: u8,
}

Bad_Const :: struct($N: bool) {
    x: u8,
}
