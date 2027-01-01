package reuse

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:testing"
import rule "rule"

@(test)
fact_encoding :: proc(t: ^testing.T) {
	a := context.allocator
	cache, cache_err := cache_make(a)
	if !testing.expect(t, cache_err == nil) {return}
	defer delete(cache.entries)
	first, first_err := capture_make(&cache, a)
	if !testing.expect(t, first_err == nil) {return}
	defer capture_destroy(&first)
	second, second_err := capture_make(&cache, a)
	if !testing.expect(t, second_err == nil) {return}
	defer capture_destroy(&second)
	add_value(&first, "one", "ab")
	add_value(&first, "two", "c")
	add_value(&second, "two", "bc")
	add_value(&second, "one", "a")
	x, y := capture_end(&first), capture_end(&second)
	testing.expect(t, x.known && y.known && !rule.same_digest(x.key, y.key))
	give_up(&second, "unknown")
	testing.expect(t, !capture_end(&second).known)
}

@(test)
record_format :: proc(t: ^testing.T) {
	a := context.allocator
	override := os.get_env_alloc("RAVEN_RUN_DIR", a)
	defer delete(override, a)
	root := override if override != "" else ".raven"
	dir, dir_err := os.make_directory_temp(root, "reuse-unit.", a)
	if !testing.expect(t, dir_err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	store := Store{dir = dir}
	key := content_digest("key")
	inputs := rule.Inputs{known = true, key = key}
	record := rule.record_of(.Passed, inputs)
	first, err := store_begin(store, record, "proof\nX", a)
	if !testing.expect(t, err == .None) {return}
	defer store_discard(&first)
	second, other_err := store_begin(store, record, "proof X", a)
	if !testing.expect(t, other_err == .None) {return}
	defer store_discard(&second)
	testing.expect(t, first.temp != second.temp)
	testing.expect(t, !store_lookup(store, key, a).intact)
	testing.expect_value(t, store_publish(&first), Store_Error.None)
	testing.expect_value(t, store_publish(&second), Store_Error.None)
	testing.expect(t, rule.may_reuse(false, inputs, store_lookup(store, key, a)))
	path, path_err := record_path(store, key, a)
	if !testing.expect(t, path_err == nil) {return}
	defer delete(path, a)
	data, read_err := os.read_entire_file(path, a)
	if !testing.expect(t, read_err == nil && len(data) > 1) {return}
	defer delete(data, a)
	for malformed in ([]string{"", "raven-verify-record 2\n", string(data[:len(data)-1])}) {
		testing.expect(t, os.write_entire_file(path, malformed) == nil)
		testing.expect(t, !store_lookup(store, key, a).intact)
	}
	data[4] ~= 1
	testing.expect(t, os.write_entire_file(path, data) == nil)
	testing.expect(t, !store_lookup(store, key, a).intact)
	testing.expect_value(t, store_drop(store, key), Store_Error.None)
}

@(private)
Fault :: struct {
	allocator: mem.Allocator,
	at, calls: int,
}

@(private)
fail_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
                  old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	// lifetime: test loop owns the fault state while this allocator is in use.
	fault := (^Fault)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		fault.calls += 1
		if fault.calls == fault.at {return nil, .Out_Of_Memory}
	}
	return fault.allocator.procedure(fault.allocator.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
allocation_failure :: proc(t: ^testing.T) {
	for at in 1..=64 {
		arena: virtual.Arena
		if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
		defer virtual.arena_destroy(&arena)
		fault := Fault{allocator = virtual.arena_allocator(&arena), at = at}
		// lifetime: this allocator borrows the iteration's fault state and arena.
		a := mem.Allocator{fail_alloc, &fault}
		cache, cache_err := cache_make(a)
		if cache_err != nil {continue}
		cap, cap_err := capture_make(&cache, a)
		if cap_err != nil {continue}
		for i in 0..<25 {add_value(&cap, "key", fmt.tprintf("value %d", i))}
		known := capture_end(&cap).known
		testing.expect_value(t, known, fault.calls < at)
	}
}

@(test)
store_allocation_failure :: proc(t: ^testing.T) {
	a := context.allocator
	override := os.get_env_alloc("RAVEN_RUN_DIR", a)
	defer delete(override, a)
	root := override if override != "" else ".raven"
	dir, err := os.make_directory_temp(root, "reuse-store-failure.", a)
	if !testing.expect(t, err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	store := Store{dir = dir}
	key := content_digest("proof inputs")
	record := rule.record_of(.Passed, rule.Inputs{known = true, key = key})
	failed, completed := 0, false
	for at in 1..=32 {
		// lifetime: allocator callback borrows fault until the pending write has been discarded.
		fault := Fault{allocator = a, at = at}
		allocator := mem.Allocator{fail_alloc, &fault}
		pending, store_err := store_begin(store, record, "proof", allocator)
		if store_err == .None {
			store_discard(&pending)
			testing.expect(t, fault.calls < at)
			completed = true
			break
		}
		failed += 1
		testing.expect_value(t, store_err, Store_Error.Out_Of_Memory)
		testing.expect(t, pending.temp == "" && pending.final == "")
		testing.expect(t, !store_lookup(store, key, a).intact)
	}
	testing.expect(t, failed > 0 && completed)
}

@(test)
tree_words :: proc(t: ^testing.T) {
	when ODIN_OS == .Windows {return}
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	dir, dir_err := os.make_directory_temp(".raven", "tree-words.", a)
	if !testing.expect(t, dir_err == nil) {return}
	defer os.remove_all(dir)
	sub := fmt.aprintf("%s/sub", dir, allocator = a)
	source := fmt.aprintf("%s/a.odin", dir, allocator = a)
	other := fmt.aprintf("%s/b.odin", sub, allocator = a)
	ignored := fmt.aprintf("%s/c.txt", dir, allocator = a)
	if !testing.expect(t, os.make_directory(sub) == nil) {return}
	if !testing.expect(t, os.write_entire_file(source, `foreign import x "system:zed"`) == nil) {return}
	if !testing.expect(t, os.write_entire_file(other, "package sub") == nil) {return}
	if !testing.expect(t, os.write_entire_file(ignored, `"system:no"`) == nil) {return}

	// lifetime: the test arena owns all the caches and the names that borrow them.
	want: rule.Inputs
	for pass in 0..<4 {
		cache, cache_err := cache_make(a)
		if !testing.expect(t, cache_err == nil) {return}
		cap, cap_err := capture_make(&cache, a)
		if !testing.expect(t, cap_err == nil) {return}
		defer capture_destroy(&cap)
		names: [dynamic]string
		names.allocator = a
		switch pass {
		case 0:
			add_tree(&cap, dir, tool = true)
			program_tree_words(&cap, dir, &names)
		case 1:
			add_tree_words(&cap, dir, &names)
		case 2:
			program_tree_words(&cap, dir, &names)
			if !testing.expect(t, os.write_entire_file(source, `foreign import x "system:new"`) == nil) {return}
			add_tree(&cap, dir, tool = true)
		case 3:
			missing := fmt.aprintf("%s/missing", dir, allocator = a)
			add_tree_words(&cap, missing, &names)
			testing.expect(t, !capture_end(&cap).known)
			testing.expect_value(t, cap.reason, fmt.aprintf("%s: input does not exist", missing, allocator = a))
			continue
		}
		got := capture_end(&cap)
		testing.expect(t, got.known)
		testing.expect_value(t, len(names), 1)
		if len(names) == 1 {testing.expect_value(t, names[0], "zed")}
		if pass == 0 {want = got} else {testing.expect_value(t, got, want)}
	}
}
