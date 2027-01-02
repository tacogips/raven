package main

import fixture "memory:fixture"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"

// This oracle never executes a dangling access or frees an address twice.
Slot :: struct {
    present: bool,
    live: bool,
    length: int,
    capacity: int,
}

release :: proc(slot: ^Slot) -> string {
    if slot.capacity == 0 {
        return ""
    }
    if !slot.live {
        return "Double_Free"
    }
    slot.live = false
    return ""
}

access :: proc(slot: Slot, index: int) -> string {
    if !slot.present {
        return "Null_Deref"
    }
    if !slot.live {
        return "Use_After_Free"
    }
    if index < 0 || index >= slot.length {
        return "Index_OOB"
    }
    return ""
}

verify_exit :: proc(slot: Slot) -> string {
    return "Memory_Leak" if slot.live && slot.capacity > 0 else ""
}

checked_call :: proc(name: string, input, divisor: u32) -> (string, u32) {
    staged := u32(42)
    slot := Slot{true, true, 1, 1}
    fault := ""
    switch name {
    case "dead_read", "dead_write", "failed_callee":
        _ = release(&slot)
        fault = access(slot, 0)
    case "dead_resize":
        _ = release(&slot)
        if !slot.live { fault = "Use_After_Free" }
    case "double_release", "double_delete":
        _ = release(&slot)
        fault = release(&slot)
    case "leak_return":
        fault = verify_exit(slot)
    case "leak_exit":
        slot.length = 0
        fault = verify_exit(slot)
    case "null_read":
        fault = access({}, 0)
    case "negative_index":
        fault = access(slot, -1)
    case "past_end":
        slot.capacity = 2
        fault = access(slot, 1)
    case "too_large":
        requested := 9
        if requested > 8 { fault = "Capacity_Exceeded" }
    case "first_fault":
        _ = release(&slot)
        if divisor == 0 {
            fault = "Div_By_Zero"
        } else {
            fault = release(&slot)
        }
    case:
        os.exit(64)
    }
    return fault, staged if fault == "" else input
}

tracked_release :: proc(tracking: ^mem.Tracking_Allocator) -> (fixture.State, u32) {
    context.allocator = mem.tracking_allocator(tracking) // lifetime: main owns the tracker through this call
    state := fixture.State{6}
    result := fixture.released(&state)
    return state, result
}

main :: proc() {
    if len(os.args) < 2 {
        os.exit(64)
    }
    switch os.args[1] {
    case "bounds":
        state := fixture.State{6}
        if len(os.args) == 3 && os.args[2] == "negative" {
            fmt.println(fixture.negative_index(&state))
        } else {
            fmt.println(fixture.past_end(&state))
        }
        os.exit(65)
    case "controls":
        state := fixture.State{6}
        result := fixture.cleanup(&state, true)
        fmt.printfln("cleanup %d %d", state.digit, result)
        tracking: mem.Tracking_Allocator
        mem.tracking_allocator_init(&tracking, context.allocator)
        defer mem.tracking_allocator_destroy(&tracking)
        state, result = tracked_release(&tracking)
        fmt.printfln("release %d %d allocations %d live %d", state.digit, result, tracking.total_allocation_count, len(tracking.allocation_map))
        // A deliberately leaking source mutant is measured before releasing its leftover storage.
        for pointer in tracking.allocation_map {
            if err := free(pointer, tracking.backing); err != nil {
                os.exit(66)
            }
        }
    case "checked":
        if (len(os.args) - 2) % 3 != 0 {
            os.exit(64)
        }
        for i := 2; i < len(os.args); i += 3 {
            input, input_ok := strconv.parse_u64(os.args[i+1])
            divisor, divisor_ok := strconv.parse_u64(os.args[i+2])
            if !input_ok || !divisor_ok || input > u64(max(u32)) || divisor > u64(max(u32)) {
                os.exit(64)
            }
            fault, state := checked_call(os.args[i], u32(input), u32(divisor))
            fmt.printfln("%s F:%s S:%s%d%s", os.args[i], fault, "{", state, "}")
        }
    case:
        os.exit(64)
    }
}
