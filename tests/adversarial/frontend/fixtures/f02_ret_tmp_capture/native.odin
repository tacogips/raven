package fx

import "core:fmt"

main :: proc() {
    {
        s := S{10}
        r := tail(&s, 5, true)
        fmt.printfln("tail ret=%d state=%d", r, s.n)
    }
    {
        s := S{10}
        r := tail_ok(&s, 5, true)
        fmt.printfln("tail_ok ret=%d state=%d", r, s.n)
    }
    {
        s := S{10}
        r := tail(&s, 5, false)
        fmt.printfln("tail_else ret=%d state=%d", r, s.n)
    }
}
