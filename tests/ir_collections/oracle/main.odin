package main

import "core:fmt"
import "core:os"
import source "collection_sample:sample"

main :: proc() {
    if len(os.args) != 2 {
        os.exit(64)
    }
    switch os.args[1] {
    case "capacity":
        a := make([dynamic]u8, 0, 1) or_else panic("cannot allocate native array oracle")
        defer delete(a)
        _ = append(&a, 2) or_else panic("cannot populate native array oracle")
        fmt.println("array", len(a) == 1, a[0] == 2)
        m := make(map[u8]u8, 2) or_else panic("cannot allocate native map oracle")
        defer delete(m)
        m[3] = 0
        m[1] = 4
        v, present := m[2]
        fmt.println("map", len(m) == 2, v == 0, !present)
        // lifetime: both calls borrow the state only until they return.
        s := source.State{mark = 4}
        fmt.println("growth", source.append_fault(&s), source.map_fault(&s))
    case "ordered_head":
        fmt.println(source.ordered_head())
    case "full_update":
        fmt.println(source.full_update())
    case:
        os.exit(64)
    }
}
