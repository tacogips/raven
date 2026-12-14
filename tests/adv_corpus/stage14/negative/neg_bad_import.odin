package neg

import "core:os"

f :: proc() -> u32 {
    return 0
}

// expect: E_IMPORT 3:1
