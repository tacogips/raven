package main

// Calls the export of fixtures/ImplBy.lean. The Lean theorem clampApi_le says
// the result is never above the limit. bindings.odin is generated next to a
// copy of this file by run.py.
import "core:fmt"
import "core:os"

main :: proc() {
    if raven_initialize() != 1 { os.exit(4) }
    fmt.printfln("IB over=%d under=%d", raven_ib_clamp(9, 3), raven_ib_clamp(2, 3))
}
