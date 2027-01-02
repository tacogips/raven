package pure_caller

import "mathlib:double"

twice :: proc(x: double.Byte) -> u8 {
    return double.twice(x)
}
