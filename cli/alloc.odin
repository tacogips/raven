package main

// Every helper assumes its memory: a failed append is silent in Odin. This allocator
// stops the process instead. Files are published only from finished text, so a stop
// cannot leave a partial result.

import "base:runtime"
import "core:os"

// Test binaries only: RAVEN_TEST_FAIL_ALLOC=N fails the Nth and every later allocation.
RAVEN_TEST_FAULTS :: #config(RAVEN_TEST_FAULTS, false)

Fatal_Allocator :: struct {
	backing:   runtime.Allocator,
	countdown: int, // allocations left before the injected failure; 0 means none
	hook:      proc(), // nil: report and exit
}

fatal_allocator :: proc(state: ^Fatal_Allocator) -> runtime.Allocator {
	// lifetime: state is owned by the caller and outlives every use of the allocator.
	return runtime.Allocator{procedure = fatal_allocator_proc, data = state}
}

out_of_memory :: proc() -> ! {
	os.write_string(os.stderr, "raven: out of memory\n")
	os.exit(EXIT_FAILURE)
}

fatal_allocator_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	result: []byte,
	err: runtime.Allocator_Error,
) {
	state := cast(^Fatal_Allocator)data
	allocating := mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed
	injected := false
	if allocating && size > 0 && state.countdown > 0 {
		if state.countdown == 1 {
			injected = true
		} else {
			state.countdown -= 1
		}
	}
	if !injected {
		result, err = state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if !allocating || size == 0 || (err == nil && result != nil) {return}
	}
	if state.hook != nil {
		state.hook()
		return nil, .Out_Of_Memory
	}
	out_of_memory()
}

fault_countdown :: proc() -> int {
	when RAVEN_TEST_FAULTS {
		buf: [32]byte
		value := os.get_env_buf(buf[:], "RAVEN_TEST_FAIL_ALLOC")
		n := 0
		for c in transmute([]byte)value {
			if c < '0' || c > '9' || n > 1 << 40 {return 0}
			n = n * 10 + int(c - '0')
		}
		return n
	} else {
		return 0
	}
}
