package fx

import "core:fmt"

main :: proc() {
    // A procedure without parameters is extracted as `pure val seven`, so the
    // Quint expression has no parentheses.
    fmt.printf("seven\t{{ fault: false, ret: %d }}\n", seven())
    fmt.printf("plus(1)\t{{ fault: false, ret: %d }}\n", plus(1))
}
