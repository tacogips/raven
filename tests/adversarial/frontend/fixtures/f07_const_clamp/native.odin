package fx

import "core:fmt"

main :: proc() {
    fmt.printfln("untyped_fold ret=%d state=-", untyped_fold())
    fmt.printfln("typed_const ret=%d state=-", typed_const())
    fmt.printfln("ordered ret=%d state=-", ordered())
    fmt.printfln("runtime_a ret=%d state=-", runtime(5, 7, 6))
    fmt.printfln("runtime_b ret=%d state=-", runtime(9, 7, 6))
    fmt.printfln("runtime_c ret=%d state=-", runtime(1, 7, 3))
    fmt.printfln("runtime_d ret=%d state=-", runtime(-5, -3, 4))
}
