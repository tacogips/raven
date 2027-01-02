package main

import "callers:caller"
import "ioext:reader"
import "mathlib:double"
import "sources:pure_caller"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"

fetch_conforms :: proc() -> bool {
    for success in ([2]bool{false, true}) {
        for input in ([3]u8{1, 7, 255}) {
            reader.set_outcome(success)
            result := reader.fetch(input)
            value := input if success else 0
            if result.ok != success || result.value != value || reader.current_outcome() != success {
                fmt.eprintfln("fetch relation failed: input=%d success=%v result=%v", input, success, result)
                return false
            }
        }
    }
    return true
}

main :: proc() {
    if len(os.args) == 2 && os.args[1] == "conformance" {
        if !fetch_conforms() do os.exit(1)
        for input in ([5]u8{0, 1, 127, 128, 255}) {
            fmt.println(input, pure_caller.twice(double.Byte{input}))
        }
        return
    }
    if len(os.args) != 3 || (os.args[1] != "true" && os.args[1] != "false") do os.exit(2)
    reader.set_outcome(os.args[1] == "true")
    digit, valid := strconv.parse_u64(os.args[2])
    if !valid || digit > u64(max(u32)) do os.exit(2)
    state := caller.State{digit = u32(digit)}
    tracker: mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracker, context.allocator)
    defer mem.tracking_allocator_destroy(&tracker)
    backing := context.allocator
    context.allocator = mem.tracking_allocator(&tracker) // lifetime: main owns tracker until cleanup
    result := caller.apply(&state) // lifetime: main owns state until the call completes
    live := len(tracker.allocation_map)
    context.allocator = backing
    for pointer in tracker.allocation_map {
        if err := free(pointer, tracker.backing); err != nil do os.exit(3)
    }
    fmt.println(state.digit, result, live)
}
