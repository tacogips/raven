#+build !windows
package main

// Complete-or-nothing publication and the allocator that stops on a failed allocation.

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"

@(private = "file")
expect_file :: proc(t: ^testing.T, path, want: string, loc := #caller_location) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, err == nil, path, loc = loc)
	testing.expect_value(t, string(data), want, loc = loc)
}

@(private = "file")
expect_entries :: proc(t: ^testing.T, directory: string, want: int, loc := #caller_location) {
	infos, err := os.read_directory_by_path(directory, -1, context.temp_allocator)
	testing.expect(t, err == nil, loc = loc)
	testing.expect_value(t, len(infos), want, loc = loc)
}

@(test)
test_publish_files :: proc(t: ^testing.T) {
	base, made := os.make_directory_temp("", "publish *", context.temp_allocator)
	if !testing.expect(t, made == nil) {return}
	defer os.remove_all(base)
	at :: proc(base, name: string) -> string {
		return strings.concatenate({base, "/", name}, context.temp_allocator)
	}
	first, second := at(base, "a"), at(base, "b")
	testing.expect_value(t, publish_files({{first, "one"}, {second, "two"}}).kind, "")
	expect_file(t, first, "one")
	expect_file(t, second, "two")

	// The second destination cannot be written, so the first keeps its content.
	testing.expect(t, os.make_directory(at(base, "d")) == nil)
	testing.expect(t, publish_files({{first, "new"}, {at(base, "d"), "x"}}).kind != "")
	expect_file(t, first, "one")
	testing.expect(t, publish_files({{first, "new"}, {at(base, "none/x"), "x"}}).kind != "")
	expect_file(t, first, "one")
	expect_entries(t, base, 3) // no temporary remains

	// A link stays a link and its target receives the text.
	testing.expect(t, os.symlink("a", at(base, "link")) == nil)
	testing.expect_value(t, publish_files({{at(base, "link"), "through"}}).kind, "")
	expect_file(t, first, "through")
	info, lstat_err := os.lstat(at(base, "link"), context.temp_allocator)
	testing.expect(t, lstat_err == nil && info.type == .Symlink)

	// Two distinct long filenames sharing a 200-byte prefix must not collide on temporary names.
	prefix := strings.repeat("x", 200, context.temp_allocator)
	long_a := at(base, strings.concatenate({prefix, "_a"}, context.temp_allocator))
	long_b := at(base, strings.concatenate({prefix, "_b"}, context.temp_allocator))
	testing.expect_value(t, publish_files({{long_a, "alpha"}, {long_b, "beta"}}).kind, "")
	expect_file(t, long_a, "alpha")
	expect_file(t, long_b, "beta")
}

@(test)
test_publish_exclusive :: proc(t: ^testing.T) {
	base, made := os.make_directory_temp("", "exclusive *", context.temp_allocator)
	if !testing.expect(t, made == nil) {return}
	defer os.remove_all(base)
	path := strings.concatenate({base, "/new"}, context.temp_allocator)
	text := "one"
	testing.expect_value(t, publish_exclusive(path, transmute([]byte)text).kind, "")
	other := "two"
	testing.expect(t, publish_exclusive(path, transmute([]byte)other).kind != "")
	expect_file(t, path, "one")
	dangling := strings.concatenate({base, "/dangling"}, context.temp_allocator)
	testing.expect(t, os.symlink("nowhere", dangling) == nil)
	testing.expect(t, publish_exclusive(dangling, transmute([]byte)other).kind != "")
	expect_entries(t, base, 2)
}

// Without a hook the allocator ends the process; the helper driver checks that with
// a binary built with RAVEN_TEST_FAULTS.
@(test)
test_fatal_allocator_fails_every_later_allocation :: proc(t: ^testing.T) {
	@(thread_local)
	calls: int
	calls = 0
	state := Fatal_Allocator{backing = context.allocator, countdown = 3, hook = proc() {calls += 1}}
	allocator := fatal_allocator(&state)
	held: [2]rawptr
	for &p in held {
		data, err := make([]byte, 8, allocator)
		testing.expect(t, err == nil && len(data) == 8)
		p = raw_data(data)
	}
	testing.expect_value(t, calls, 0)
	for attempt in 1 ..= 3 {
		_, err := make([]byte, 8, allocator)
		testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
		testing.expect_value(t, calls, attempt)
	}
	// Releasing and empty requests are not allocations.
	for p in held {free(p, allocator)}
	_, _ = make([]byte, 0, allocator)
	testing.expect_value(t, calls, 3)
}
