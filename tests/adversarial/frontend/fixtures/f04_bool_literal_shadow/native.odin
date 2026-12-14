package fx

import "core:fmt"

main :: proc() {
    fmt.printfln("yes ret=%d state=-", int(yes()))
    fmt.printfln("pick ret=%d state=-", pick(1 == 1, 9))
    fmt.printfln("is_pos ret=%d state=-", int(is_pos(3)))
}
