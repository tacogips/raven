package main

// Calls a verified export without raven_initialize(). The generated wrapper
// must refuse; reaching the println means the guard is missing.
import "core:fmt"
import lean "../../../lean-odin"

main :: proc() {
    fmt.println("result", lean.raven_clamp(1, 2))
}
