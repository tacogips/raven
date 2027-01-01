package main

import "core:os"
import "core:strings"
import "core:time"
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

@(test)
test_builds_odin_supervisor :: proc(t: ^testing.T) {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux {
		testing.expect_value(t, supervise("/bin/sh", {"-c", "exit 0", "test"}), 1)
		testing.expect_value(t, supervise("/bin/sh", {"-c", `eval "printf '\001' >&${1#-complete:}"`, "test"}), 0)
		testing.expect_value(t, supervise("/bin/sh", {"-c", "exit 3", "test"}), 3)
		testing.expect_value(t, supervise("/bin/sh", {"-c", "kill -9 $$", "test"}), 137)

		python, found := find_tool("python3")
		if !testing.expect(t, found) {return}
		dir, err := os.make_directory_temp("", "raven-supervisor-", context.allocator)
		if !testing.expect(t, err == nil) {return}
		defer delete(dir)
		defer os.remove_all(dir)
		release := join_path(dir, "release")
		result := join_path(dir, "result")
		defer delete(release)
		defer delete(result)
		helper :: `import os, pathlib, sys, time
release, result = map(pathlib.Path, sys.argv[1:3])
if os.fork():
    os._exit(0)
deadline = time.monotonic() + 5
while not release.exists() and time.monotonic() < deadline:
    time.sleep(.01)
os.close(int(sys.argv[3].split(":")[1]))
result.write_text("released" if release.exists() else "timed out")
`
		testing.expect_value(t, supervise(python, {"-c", helper, release, result}), 1)
		testing.expect_value(t, os.write_entire_file(release, ""), nil)
		start := time.now()
		for time.since(start) < 10*time.Second {
			if data, read_err := os.read_entire_file(result, context.allocator); read_err == nil {
				defer delete(data)
				if len(data) > 0 {
					testing.expect_value(t, string(data), "released")
					return
				}
			}
			time.sleep(10*time.Millisecond)
		}
		testing.expect(t, false, "test helper did not close its copy of the completion pipe")
	}
}
