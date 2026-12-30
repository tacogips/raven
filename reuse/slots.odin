package reuse

import "core:mem"

Slot_Pool :: struct {
	dir: string, // lifetime: borrowed from the pool's caller.
	count: int,
	ticket: File_Lock,
	number: u64,
	allocator: mem.Allocator,
}

Slot :: struct {
	lock: File_Lock,
	index: int,
}

Slot_Result :: enum {Failed, Waiting, Got}

slot_count :: proc(cores: int, memory: i64) -> int {
	cpu_limit := clamp(cores, 0, 104)*5/8
	if memory > 0 {cpu_limit = min(cpu_limit, int(min(64, memory / (3 * 1024 * 1024 * 1024))))}
	return clamp(cpu_limit, 2, 64)
}
