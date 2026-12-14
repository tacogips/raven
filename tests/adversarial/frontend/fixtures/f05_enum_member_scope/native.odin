package fx

import "core:fmt"

main :: proc() {
    fmt.printfln("eb ret=%d state=-", eb())
    fmt.printfln("ec ret=%d state=-", ec())
    fmt.printfln("is_b ret=%d state=-", int(is_b(2)))
    fmt.printfln("fr ret=%d state=-", fr())
}
