#+test
package main

import "core:mem/virtual"
import "core:os"
import "core:testing"
import "../reuse"
import "../reuse/rule"

Apple_Test_Install :: struct {dev, clang, sdk: string}
Apple_Test_Switch :: enum {None, Selection, Between, Round_Trip, Replace}
Apple_Test_Answers :: struct {
	a, b: Apple_Test_Install,
	scenario: Apple_Test_Switch,
	selected_b, changed: bool,
	queries: int,
}

// Only apple_tools_snapshot uses this fixture, on the test's own thread.
@(private = "file")
apple_test_answers: Apple_Test_Answers

apple_test_install :: proc(root: string) -> (Apple_Test_Install, bool) {
	dev := join_path(root, "Developer")
	bin := join_path(dev, "usr/bin")
	sdk := join_path(dev, "SDKs/MacOSX.sdk")
	if os.make_directory_all(bin) != nil || os.make_directory_all(sdk) != nil {return {}, false}
	clang := join_path(bin, "clang")
	for path in ([5]string{clang, join_path(bin, "ld"), join_path(bin, "dsymutil"),
	                      join_path(sdk, "SDKSettings.json"), join_path(root, "version.plist")}) {
		if os.write_entire_file(path, "fixture") != nil || os.chmod(path, {.Read_User, .Write_User, .Execute_User}) != nil {
			return {}, false
		}
	}
	return {dev, clang, sdk}, true
}

apple_test_query :: proc(path: string, args: ..string) -> (string, bool) {
	// lifetime: the test fixture owns answers until apple_tools_snapshot returns.
	f := &apple_test_answers
	if path == APPLE_SELECT {
		dev := f.b.dev if f.selected_b else f.a.dev
		if f.scenario == .Selection {f.selected_b = true}
		return dev, true
	}
	if path != APPLE_XCRUN {return "", false}
	f.queries += 1
	switch f.scenario {
	case .None, .Selection:
	case .Between:
		if f.queries == 2 {f.selected_b = true}
	case .Round_Trip:
		f.selected_b = true
	case .Replace:
		if f.queries == 2 {
			f.changed = os.write_entire_file(join_path(f.a.dev, "../version.plist"), "new version") == nil
		}
	}
	selected := f.b if f.selected_b else f.a
	if f.scenario == .Round_Trip && f.queries == 2 {f.selected_b = false}
	return selected.sdk if args[2] == "--show-sdk-path" else selected.clang, true
}

// lifetime: state and the cache allocations are owned by the test arena.
apple_test_capture :: proc(state: ^Verify_Reuse) -> rule.Inputs {
	cache, cache_err := reuse.cache_make(context.allocator)
	if cache_err != nil {return {}}
	c, cap_err := reuse.capture_make(&cache, context.allocator)
	if cap_err != nil {return {}}
	defer reuse.capture_destroy(&c)
	reuse_add_tool(state, &c, .Clang)
	return reuse.capture_end(&c)
}

@(test)
apple_tools_snapshot :: proc(t: ^testing.T) {
	when ODIN_OS != .Darwin {return}
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	alloc := context.allocator
	fixture, err := os.make_directory_temp("", "raven-apple-test-*", alloc)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(fixture)
	tmp, path_err := os.get_absolute_path(fixture, alloc)
	if !testing.expect(t, path_err == nil) {return}
	defer apple_test_answers = {}
	a, a_ok := apple_test_install(join_path(tmp, "A"))
	b, b_ok := apple_test_install(join_path(tmp, "B"))
	if !testing.expect(t, a_ok && b_ok) {return}

	for scenario in ([4]Apple_Test_Switch{.Selection, .Between, .Round_Trip, .Replace}) {
		apple_test_answers = {a = a, b = b, scenario = scenario}
		dir := join_path(tmp, "memo")
		key := reuse.hex_digest(reuse.content_digest(a.dev))
		memo := join_path(dir, string(key[:]))
		state := Apple_Tools{dir = dir, ask = apple_test_query}
		testing.expectf(t, !apple_tools(&state, alloc), "accepted %v", scenario)
		testing.expectf(t, !os.exists(memo), "published %v", scenario)
		testing.expect(t, apple_test_answers.queries == 2)
		if scenario == .Replace {testing.expect(t, apple_test_answers.changed)}
		apple_test_answers = {a = a, b = b}
		state = {dir = dir, ask = apple_test_query}
		testing.expect(t, apple_tools(&state, alloc) && state.sdk == a.sdk && state.clang == a.clang)
		testing.expect(t, apple_tools(&state, alloc) && apple_test_answers.queries == 2)
		apple_test_answers.selected_b = true
		testing.expect(t, apple_key(&state, alloc) == "")
		apple_test_answers.selected_b = false
		testing.expect(t, apple_key(&state, alloc) == "")
		if !testing.expect(t, os.remove_all(dir) == nil) {return}
	}

	alias := join_path(tmp, "Selected")
	if !testing.expect(t, os.symlink(a.dev, alias) == nil) {return}
	apple_test_answers = {a = {alias, a.clang, a.sdk}, b = b}
	state := Verify_Reuse{allocator = alloc}
	state.apple = {dir = join_path(tmp, "records"), ask = apple_test_query}
	if !testing.expect(t, apple_tools(&state.apple, alloc)) {return}
	// Give the legacy SDK field a value so M3 starts with a known key and
	// must fail when an installation identity changes.
	state.tools[.Clang] = {loaded = true, apple = true, real = true, path = a.clang, sdk = a.sdk}
	before := apple_test_capture(&state)
	if !testing.expect(t, before.known) {return}
	for path in ([3]string{join_path(dirname(a.clang), "ld"), join_path(a.dev, "../version.plist"), join_path(a.sdk, "SDKSettings.json")}) {
		if !testing.expect(t, os.write_entire_file(path, "replacement fixture") == nil) {return}
		old := state.apple.record
		new := apple_record(alias, a.sdk, a.clang, alloc)
		testing.expect(t, new != "" && new != old)
		testing.expect(t, !apple_test_capture(&state).known)
		state.apple.ok, state.apple.record = true, new
		after := apple_test_capture(&state)
		testing.expect(t, after.known && !rule.same_digest(before.key, after.key))
		before = after
	}
	if !testing.expect(t, os.remove(alias) == nil && os.symlink(b.dev, alias) == nil) {return}
	testing.expect(t, !apple_test_capture(&state).known)
	new_record := apple_record(alias, b.sdk, b.clang, alloc)
	testing.expect(t, new_record != "" && new_record != state.apple.record)
	state.apple.ok, state.apple.record, state.apple.sdk, state.apple.clang = true, new_record, b.sdk, b.clang
	after := apple_test_capture(&state)
	testing.expect(t, after.known && !rule.same_digest(before.key, after.key))

	testing.expect(t, os.remove(join_path(b.sdk, "SDKSettings.json")) == nil)
	testing.expect(t, apple_record(alias, b.sdk, b.clang, alloc) == "")
}
