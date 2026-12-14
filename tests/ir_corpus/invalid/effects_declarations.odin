package corpus

import "core:fmt"

counter: u32
total := 0

foreign import libc "system:c"

foreign libc {
    abs :: proc(x: i32) -> i32 ---
}

// expect: E_IMPORT 3:1
// expect: E_GLOBAL_VAR 5:1
// expect: E_GLOBAL_VAR 6:1
// expect: E_FOREIGN 8:1
// expect: E_FOREIGN 10:1
