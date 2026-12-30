#+build !windows
package reuse

import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
verify_slot_defaults :: proc(t: ^testing.T) {
	GiB :: i64(1024 * 1024 * 1024)
	for c in ([6]struct{cores: int, memory: i64, slots: int}{
		{10, 32*GiB, 6}, {4, 16*GiB, 2}, {8, 8*GiB, 2},
		{64, 256*GiB, 40}, {128, 1024*GiB, 64}, {10, 0, 6},
	}) {
		testing.expect_value(t, slot_count(c.cores, c.memory), c.slots)
	}
}

@(test)
verify_slot_older_ticket :: proc(t: ^testing.T) {
	a := context.allocator
	dir, err := os.make_directory_temp(".raven", "slot-test.", a)
	if !testing.expect(t, err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	path, path_err := strings.concatenate({dir, "/ticket.0000000000000001"}, a)
	if !testing.expect(t, path_err == nil) {return}
	defer delete(path, a)
	testing.expect_value(t, slot_older_ticket(path, time.now(), a), Slot_Result.Got)
	lock, status := file_lock(path, false, false, false, a)
	if !testing.expect_value(t, status, Lock_Result.Locked) {return}
	testing.expect_value(t, slot_older_ticket(path, time.now(), a), Slot_Result.Waiting)
	file_unlock(&lock)
	testing.expect_value(t, slot_older_ticket(path, time.now(), a), Slot_Result.Got)
	testing.expect(t, !os.exists(path))
	if !testing.expect(t, os.make_directory(path) == nil) {return}
	testing.expect_value(t, slot_older_ticket(path, time.now(), a), Slot_Result.Failed)
}

@(test)
verify_slot_release_inherited :: proc(t: ^testing.T) {
	a := context.allocator
	dir, dir_err := os.make_directory_temp(".raven", "slot-test.", a)
	if !testing.expect(t, dir_err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	full, real_err := os.get_absolute_path(dir, a)
	if !testing.expect(t, real_err == nil) {return}
	defer delete(full, a)
	pool := Slot_Pool{dir = full, count = 1, allocator = a}
	slot, status := slot_try(&pool)
	defer slot_leave(&pool)
	if !testing.expect_value(t, status, Slot_Result.Got) {return}
	defer slot_release(&slot)
	input, keep_open, pipe_err := os.pipe()
	if !testing.expect(t, pipe_err == nil) {return}
	if !testing.expect(t, slot_lend(slot, true)) {
		os.close(input)
		os.close(keep_open)
		return
	}
	// The child keeps the inherited description open until the test closes its pipe.
	child, spawn_err := os.process_start({command = {"/bin/cat"}, stdin = input})
	reset := slot_lend(slot, false)
	os.close(input)
	if !testing.expect(t, spawn_err == nil) {
		os.close(keep_open)
		return
	}
	testing.expect(t, reset)
	testing.expect(t, slot_taken(full, 0, a))
	slot_release(&slot)
	testing.expect(t, !slot_taken(full, 0, a), "release must unlock the inherited open file description")
	testing.expect(t, os.close(keep_open) == nil)
	state, wait_err := os.process_wait(child)
	testing.expect(t, wait_err == nil && state.exited && state.exit_code == 0)
}
