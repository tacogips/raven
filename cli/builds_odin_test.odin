package main

@(require) import "base:runtime"
import "core:os"
@(require) import "core:strconv"
import "core:strings"
@(require) import "core:sys/posix"
@(require) import "core:time"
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

when ODIN_TEST && (ODIN_OS == .Darwin || ODIN_OS == .Linux) {
	@(private = "file")
	SUPERVISOR_FIXTURE_ARG :: "--raven-private-supervisor-fixture"
	@(private = "file")
	SUPERVISOR_FIXTURE_SETUP_ERROR :: 125

	// Intercept only the fixture invocation, before the Odin test runner parses argv.
	@(init, private = "file")
	supervisor_fixture_init :: proc "contextless" () {
		args := os.args
		if len(args) < 2 || args[1] != SUPERVISOR_FIXTURE_ARG {return}
		if len(args) < 4 {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}

		context = runtime.default_context()
		PREFIX :: "-complete:"
		completion := args[len(args)-1]
		if !strings.has_prefix(completion, PREFIX) {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}
		number := completion[len(PREFIX):]
		for digit in number {
			if digit < '0' || digit > '9' {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}
		}
		n, ok := strconv.parse_u64(number, 10)
		if !ok || n < 3 || n > u64(max(i32)) {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}
		writer := posix.FD(n)
		flags := posix.fcntl(writer, .GETFL)
		if flags == -1 {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}
		access := transmute(posix.O_Flags)flags & posix.O_ACCMODE
		if access != {.WRONLY} && access != {.RDWR} {
			posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)
		}

		mode := args[2]
		if mode == "inherit-writer" {
			if len(args) != 7 || args[3] == "" || args[4] == "" || args[5] == "" {
				posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)
			}
			// os.args borrows these NUL-terminated strings from the original POSIX argv.
			release := cstring(raw_data(args[3]))
			result := cstring(raw_data(args[4]))
			staged := cstring(raw_data(args[5]))
			deadline: posix.timespec
			if posix.clock_gettime(.MONOTONIC, &deadline) != .OK {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}
			deadline.tv_sec += 5
			switch posix.fork() {
			case -1: posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)
			case 0: supervisor_fixture_wait(writer, release, result, staged, deadline)
			case: posix._exit(0)
			}
		}

		if len(args) != 4 {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}
		switch mode {
		case "no-mark":
			posix._exit(0)
		case "mark":
			mark := [1]byte{0x01}
			if posix.write(writer, &mark[0], 1) != 1 {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}
			posix._exit(0)
		case "exit-3":
			posix._exit(3)
		case "sigkill":
			posix.kill(posix.getpid(), .SIGKILL)
		}
		posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)
	}

	@(private = "file")
	supervisor_fixture_wait :: proc "contextless" (writer: posix.FD, release, result, staged: cstring, deadline: posix.timespec) -> ! {
		outcome := "timed out"
		poll_interval := posix.timespec{tv_nsec = 10_000_000}
		for {
			now: posix.timespec
			if posix.clock_gettime(.MONOTONIC, &now) != .OK {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}
			if now.tv_sec > deadline.tv_sec || (now.tv_sec == deadline.tv_sec && now.tv_nsec >= deadline.tv_nsec) {
				break
			}
			if posix.access(release) == .OK {
				outcome = "released"
				break
			}
			if posix.errno() != .ENOENT {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}
			if posix.nanosleep(&poll_interval, nil) != .OK && posix.errno() != .EINTR {
				posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)
			}
		}

		// Fix the outcome before closing the pipe so an EOF wait cannot release us late.
		if posix.close(writer) != .OK {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}
		output := posix.open(staged, {.WRONLY, .CREAT, .EXCL}, {.IRUSR, .IWUSR})
		if output < 0 {posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)}
		if posix.write(output, raw_data(outcome), len(outcome)) != len(outcome) ||
		   posix.close(output) != .OK || posix.rename(staged, result) != 0 {
			posix._exit(SUPERVISOR_FIXTURE_SETUP_ERROR)
		}
		posix._exit(0)
	}
}

@(test)
test_builds_odin_supervisor :: proc(t: ^testing.T) {
	when ODIN_TEST && (ODIN_OS == .Darwin || ODIN_OS == .Linux) {
		executable, path_err := os.get_executable_path(context.allocator)
		if !testing.expect(t, path_err == nil) {return}
		defer delete(executable)
		if !testing.expect(t, is_absolute(executable)) {return}

		testing.expect_value(t, supervise(executable, {SUPERVISOR_FIXTURE_ARG, "no-mark"}), 1)
		testing.expect_value(t, supervise(executable, {SUPERVISOR_FIXTURE_ARG, "mark"}), 0)
		testing.expect_value(t, supervise(executable, {SUPERVISOR_FIXTURE_ARG, "exit-3"}), 3)
		testing.expect_value(t, supervise(executable, {SUPERVISOR_FIXTURE_ARG, "sigkill"}), 137)

		dir, err := os.make_directory_temp("", "raven-supervisor-", context.allocator)
		if !testing.expect(t, err == nil) {return}
		defer delete(dir)
		defer os.remove_all(dir)
		release := join_path(dir, "release")
		result := join_path(dir, "result")
		staged := join_path(dir, "result.pending")
		defer delete(release)
		defer delete(result)
		defer delete(staged)
		status := supervise(executable, {SUPERVISOR_FIXTURE_ARG, "inherit-writer", release, result, staged})
		if !testing.expect_value(t, status, 1) {return}
		if !testing.expect_value(t, os.write_entire_file(release, ""), nil) {return}
		start := time.now()
		for time.since(start) < 10*time.Second {
			if data, read_err := os.read_entire_file(result, context.allocator); read_err == nil {
				defer delete(data)
				testing.expect_value(t, string(data), "released")
				return
			}
			time.sleep(10*time.Millisecond)
		}
		testing.expect(t, false, "test helper did not close its copy of the completion pipe")
	}
}
