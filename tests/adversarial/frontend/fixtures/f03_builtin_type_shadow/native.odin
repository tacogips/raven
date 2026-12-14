package fx

import "core:fmt"

main :: proc() {
    fmt.printfln("add ret=%d state=-", add(2147483647, 1))
    fmt.printfln("narrow ret=%d state=-", narrow(0x1234))
    fmt.printfln("add16 ret=%d state=-", add16(32767, 1))
}
