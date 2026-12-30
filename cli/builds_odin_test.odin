package main

import "core:os"
import "core:strings"
import "core:testing"

@(test)
test_builds_odin_runner_patch :: proc(t: ^testing.T) {
	path, alloc_err := strings.concatenate({ODIN_ROOT, "/core/testing/runner.odin"})
	if !testing.expect(t, alloc_err == nil) {return}
	defer delete(path)
	data, err := os.read_entire_file(path, context.allocator)
	if !testing.expect(t, err == nil) {return}
	defer delete(data)
	source := string(data)
	patched, ok, patch_err := patch_runner(source, context.allocator)
	defer delete(patched)
	testing.expect(t, patch_err == nil && ok)
	testing.expect_value(t, strings.count(patched, "\n"), strings.count(source, "\n"))
	for pair in RUNNER_PATCH {
		without, allocated := strings.replace_all(source, pair.old, "")
		if !testing.expect(t, allocated) {return}
		defer delete(without)
		twice, twice_err := strings.concatenate({source, pair.old})
		if !testing.expect(t, twice_err == nil) {return}
		defer delete(twice)
		for invalid in ([2]string{without, twice}) {
			result, accepted, invalid_err := patch_runner(invalid, context.allocator)
			defer delete(result)
			testing.expect(t, invalid_err == nil && !accepted && result == "")
		}
	}
}

@(test)
test_builds_odin_arguments :: proc(t: ^testing.T) {
	opts, problem := odin_build_args({"test", "./layout", "--fresh", "--slots", "2", "-vet", "--", "-tests:a,b", "-threads:2"})
	defer delete(opts.flags)
	testing.expect(t, problem == "" && opts.test && opts.fresh && opts.slots == 2)
	testing.expect(t, len(opts.flags) == 1 && len(opts.arguments) == 2)
}
