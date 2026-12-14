package fx

import "core:fmt"

main :: proc() {
    {
        s := S{10}
        r := shadow_infer(&s, 5)
        fmt.printfln("infer ret=%d state=%d", r, s.n)
    }
    {
        s := S{10}
        r := shadow_typed(&s, 7)
        fmt.printfln("typed ret=%d state=%d", r, s.n)
    }
    {
        s := S{10}
        r := shadow_plain(&s, 7)
        fmt.printfln("plain ret=%d state=%d", r, s.n)
    }
}
