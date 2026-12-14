package fx

import "core:fmt"

show_rec :: proc(label: string, r: Rec) {
    fmt.printfln("%s ret=%d,%d,%d state=-", label, int(r.lv), int(r.on), r.n)
}

main :: proc() {
    fmt.printfln("scope1 ret=%d state=-", scope(3))
    fmt.printfln("scope2 ret=%d state=-", scope(-40))
    fmt.printfln("scope3 ret=%d state=-", scope(2147483647))
    fmt.printfln("sw1 ret=%d state=-", sw(.Neg, 0))
    fmt.printfln("sw2 ret=%d state=-", sw(.Zero, 5))
    fmt.printfln("sw3 ret=%d state=-", sw(.One, 255))
    fmt.printfln("sw4 ret=%d state=-", sw(.Big, 77))
    fmt.printfln("ecast1 ret=%d state=-", ecast(.Neg))
    fmt.printfln("ecast2 ret=%d state=-", ecast(.Big))
    fmt.printfln("next1 ret=%d state=-", int(next(.Neg)))
    fmt.printfln("next2 ret=%d state=-", int(next(.One)))
    fmt.printfln("next3 ret=%d state=-", int(next(.Big)))
    show_rec("mk1", mk(.Neg))
    show_rec("mk2", mk(.Zero))
    show_rec("mk3", mk(.One))
    fmt.printfln("use1 ret=%d state=-", use(.One))
    fmt.printfln("use2 ret=%d state=-", use(.Zero))
    fmt.printfln("use3 ret=%d state=-", use(.Neg))
}
