package main

import "core:fmt"
import "core:os"
import "core:strconv"

main :: proc() {
    if len(os.args) != 2 {
        os.exit(64)
    }
    divisor, ok := strconv.parse_uint(os.args[1])
    if !ok {
        os.exit(64)
    }
    fmt.println(u32(1000) / u32(divisor))
}
