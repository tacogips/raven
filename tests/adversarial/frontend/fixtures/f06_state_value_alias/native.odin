package fx

import "core:fmt"

show :: proc(label: string, ret: string, s: Big) {
    fmt.printfln("%s ret=%s state=%d,%d,%d,%d,%d,%d", label, ret, s.a, s.b, s.c, s.d, s.e, s.f)
}

main :: proc() {
    {
        s := Big{1, 2, 3, 4, 5, 6}
        r := outer(&s)
        show("outer", fmt.tprintf("%d", r), s)
    }
    {
        s := Big{1, 2, 3, 4, 5, 6}
        outer_set(&s)
        show("outer_set", "-", s)
    }
    {
        s := Big{1, 2, 3, 4, 5, 6}
        flip_state(&s)
        show("flip_state", "-", s)
    }
    {
        s := Big{1, 2, 3, 4, 5, 6}
        rot(&s)
        show("rot", "-", s)
    }
    {
        s := Big{1, 2, 3, 4, 5, 6}
        r := outer_copy(&s)
        show("outer_copy", fmt.tprintf("%d", r), s)
    }
}
