package corpus

f :: proc(a: int) -> u8 { return 0 }
g :: proc(a: uint) -> u8 { return 0 }
h :: proc(a: uintptr) -> u8 { return 0 }

// expect: E_PLATFORM_INT 3:14
// expect: E_PLATFORM_INT 4:14
// expect: E_PLATFORM_INT 5:14
