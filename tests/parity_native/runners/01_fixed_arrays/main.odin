package main

import "core:fmt"
import "core:os"
import p "raven:packages/01_fixed_arrays"

show :: proc(tag: string, g: p.Grid) {
    fmt.printfln("%s cells=%v totals=%v", tag, g.cells, g.totals)
}

main :: proc() {
    base := p.Grid{cells = {{1, -2, 3}, {100, 200, -300}}, totals = {2, 0}}
    if len(os.args) > 1 {
        // Out-of-domain vectors expected to trap natively.
        g := base
        switch os.args[1] {
        case "fault:get_row_oob":
            r := u32(len(os.args)) + 0 // 2
            fmt.println(p.grid_get(g, r, 0))
        case "fault:get_col_oob":
            c := u32(len(os.args)) + 1 // 3
            fmt.println(p.grid_get(g, 0, c))
        case:
            os.exit(64)
        }
        return
    }
    fmt.println("get00", p.grid_get(base, 0, 0))
    fmt.println("get12", p.grid_get(base, 1, 2))
    g := base
    p.grid_add_cell(&g, 0, 1, 5)
    show("add01+5", g)
    p.grid_add_cell(&g, 1, 2, -700)
    show("add12-700", g)
    p.grid_add_cell(&g, 1, 0, 32667)
    show("add10+32667", g)
    p.grid_zero(&g)
    show("zero", g)
}
