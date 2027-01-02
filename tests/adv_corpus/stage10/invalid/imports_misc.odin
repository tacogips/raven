package corpus

import "core:fmt"
import s "raven:spec"

Cell :: struct {
    v: u8,
}

dyn :: proc() -> u8 {
    return 0
}

compare :: proc(a: [2]u8, b: [2]u8) -> bool {
    return a + b != b
}

designated :: proc() -> u8 {
    a := [3]u8{0 = 1, 2 = 3}
    return a[0]
}

// expect: E_IMPORT 3:1
// expect: E_IMPORT 4:1
// expect: E_TYPE_MISMATCH 15:12
// expect: E_UNSUPPORTED_SYNTAX 19:16
// expect: E_UNSUPPORTED_SYNTAX 19:23
