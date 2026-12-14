package fx

import "core:fmt"

show :: proc(label: string, ret: string, s: St) {
    fmt.printfln("%s ret=%s state=%d,%d,%d,%d", label, ret, s.p.lo, s.p.hi, s.total, int(s.on))
}

num :: proc(v: u32) -> string {
    return fmt.tprintf("%d", v)
}

main :: proc() {
    {
        s := St{{250, 2}, 4294967290, false}
        r := add(&s, 9)
        show("add", num(r), s)
    }
    {
        s := St{{1, 2}, 10, false}
        r := twice(&s, 3)
        show("twice", num(r), s)
    }
    {
        s := St{{5, 6}, 10, false}
        r := snap(&s)
        show("snap_off", num(u32(r)), s)
    }
    {
        s := St{{5, 6}, 10, true}
        r := snap(&s)
        show("snap_on", num(u32(r)), s)
    }
    {
        s := St{{5, 6}, 10, true}
        early(&s, 0)
        show("early0", "-", s)
    }
    {
        s := St{{5, 6}, 10, true}
        early(&s, 4)
        show("early4", "-", s)
    }
    {
        s := St{{5, 6}, 10, true}
        r := tail(&s, 4)
        show("tail4", num(r), s)
    }
    {
        s := St{{5, 6}, 10, true}
        r := tail(&s, 2)
        show("tail2", num(r), s)
    }
    {
        s := St{{5, 6}, 10, true}
        swap(&s)
        show("swap", "-", s)
    }
}
