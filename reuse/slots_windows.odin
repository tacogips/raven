#+build windows
package reuse

import "core:mem"

slot_try :: proc(p: ^Slot_Pool) -> (Slot, Slot_Result) {return {}, .Failed}
slot_leave :: proc(p: ^Slot_Pool) {}
slot_release :: proc(s: ^Slot) {}
slot_lend :: proc(s: Slot, on: bool) -> bool {return false}
slot_taken :: proc(dir: string, index: int, allocator: mem.Allocator) -> bool {return false}
