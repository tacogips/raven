#+test
#+build !windows
package reuse

import "core:mem"
import "core:os"
import "core:testing"
import rule "rule"

@(test)
description_round_trip :: proc(t: ^testing.T) {
	allocator := context.allocator
	old, err := capture_make(nil, allocator)
	if !testing.expect_value(t, err, mem.Allocator_Error(nil)) {return}
	defer capture_destroy(&old)
	add_value(&old, "removed", "old")
	add_value(&old, "same tag", "one")
	add_value(&old, "same tag", "two")
	add_value(&old, "changed", "one")
	before := capture_end(&old)
	first := capture_describe(&old, before.key, allocator)
	defer delete(first, allocator)

	reordered, reorder_err := capture_make(nil, allocator)
	if !testing.expect_value(t, reorder_err, mem.Allocator_Error(nil)) {return}
	defer capture_destroy(&reordered)
	add_value(&reordered, "changed", "one")
	add_value(&reordered, "same tag", "two")
	add_value(&reordered, "same tag", "one")
	add_value(&reordered, "removed", "old")
	again := capture_describe(&reordered, capture_end(&reordered).key, allocator)
	defer delete(again, allocator)
	testing.expect_value(t, first, again)
	reordered.group = "tree:group"
	add_value(&reordered, "extra", "x")
	add_value(&old, "extra", "x")
	testing.expect_value(t, capture_end(&reordered).key, capture_end(&old).key)

	current, current_err := capture_make(nil, allocator)
	if !testing.expect_value(t, current_err, mem.Allocator_Error(nil)) {return}
	defer capture_destroy(&current)
	add_value(&current, "same tag", "two")
	add_value(&current, "added", "new")
	add_value(&current, "changed", "two")
	add_value(&current, "same tag", "one")
	now := capture_describe(&current, capture_end(&current).key, allocator)
	defer delete(now, allocator)

	dir, dir_err := os.make_directory_temp(".raven", "raven-describe.", allocator)
	if !testing.expect(t, dir_err == nil) {return}
	defer delete(dir, allocator)
	defer os.remove_all(dir)
	store := Store{dir = dir}
	pending, begin_err := store_begin(store, rule.record_of(.Passed, before), "part", allocator)
	if !testing.expect_value(t, begin_err, Store_Error.None) {return}
	defer store_discard(&pending)
	testing.expect_value(t, store_publish(&pending), Store_Error.None)
	testing.expect_value(t, inputs_save(store, "part", first, allocator), Store_Error.None)
	names, ok := inputs_difference(store, "part", now, allocator)
	defer {
		for name in names {delete(name, allocator)}
		delete(names, allocator)
	}
	testing.expect(t, ok)
	if testing.expect_value(t, len(names), 3) {
		testing.expect_value(t, names[0], "added")
		testing.expect_value(t, names[1], "changed")
		testing.expect_value(t, names[2], "removed")
	}
	for at in 1..=2 {
		fault := Fault{allocator = allocator, at = at}
		// lifetime: each fault allocator borrows the current iteration's state.
		failing := mem.Allocator{fail_alloc, &fault}
		unwritten := capture_describe(&old, before.key, failing)
		testing.expect_value(t, unwritten, "")
		delete(unwritten, failing)
	}
	for at in 1..=32 {
		fault := Fault{allocator = allocator, at = at}
		// lifetime: the fault state lives through release of the returned names.
		failing := mem.Allocator{fail_alloc, &fault}
		changed, accepted := inputs_difference(store, "part", now, failing)
		testing.expect_value(t, accepted, fault.calls < at)
		for name in changed {delete(name, failing)}
		delete(changed, failing)
		if accepted {break}
	}
	path, path_err := inputs_path(store, "part", allocator)
	if !testing.expect(t, path_err == nil) {return}
	defer delete(path, allocator)
	oversize, buffer_err := make([]byte, INPUTS_LIMIT+1, allocator)
	if !testing.expect(t, buffer_err == nil) {return}
	defer delete(oversize, allocator)
	for bad in ([2][]byte{transmute([]byte)first[:len(first)-1], oversize}) {
		testing.expect(t, os.write_entire_file(path, bad) == nil)
		refused, readable := inputs_difference(store, "part", now, allocator)
		testing.expect(t, !readable && len(refused) == 0)
	}
	testing.expect(t, os.remove(path) == nil && os.make_directory(path) == nil)
	refused, readable := inputs_difference(store, "part", now, allocator)
	testing.expect(t, !readable && len(refused) == 0)
}
