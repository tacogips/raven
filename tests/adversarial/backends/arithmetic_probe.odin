package main

import "core:fmt"
import "core:os"
import "core:strconv"

main :: proc() {
    if len(os.args) != 3 {
        os.exit(64)
    }
    d, ok := strconv.parse_int(os.args[2])
    if !ok || (d != 0 && d != 2) {
        os.exit(64)
    }
    switch os.args[1] {
    case "div":
        fmt.println(i8(5) / i8(d))
    case "u32_div":
        fmt.println(u32(100) / u32(d))
    case "rem":
        fmt.println(i8(5) % i8(d))
    case:
        os.exit(64)
    }
}
