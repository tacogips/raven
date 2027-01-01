package main

import "core:mem"
import "core:strings"

// Exact texts in the pinned core/testing/runner.odin. Keep source line numbers.
RUNNER_PATCH :: [?]struct {old, replacement: string}{
	{"\ttest_names: string,\n}", "\ttest_names: string, complete: bool, done: int, threads: int, seed: u64, has_seed: bool,\n}"},
	{"\t\t} else if arg == \"-help\" {", "\t\t} else if arg == \"-complete\" {opts.complete = true} else if strings.starts_with(arg, \"-complete:\") { n, ok := strconv.parse_int(arg[10:], 10); if !ok || n < 3 || !raven_hold(n) {fmt.wprintfln(stderr, \"Invalid value in '%v'\", arg); os.exit(2)}; opts.done = n } else if strings.starts_with(arg, \"-threads:\") { n, ok := strconv.parse_int(arg[9:], 10); if !ok || n < 1 {fmt.wprintfln(stderr, \"Invalid value in '%v'\", arg); os.exit(2)}; opts.threads = n } else if strings.starts_with(arg, \"-seed:\") { n, ok := strconv.parse_u64(arg[6:], 10); if !ok {fmt.wprintfln(stderr, \"Invalid value in '%v'\", arg); os.exit(2)}; opts.seed, opts.has_seed = n, true\t\t} else if arg == \"-help\" {"},
	{"@(require) import \"core:strings\"", "@(require) import \"core:strings\"; import \"core:strconv\""},
	{"\t\tfor selector in strings.split_iterator(&index_list, \",\") {", "\t\tmissing := false; defer if missing {os.exit(1)}; for selector in strings.split_iterator(&index_list, \",\") {"},
	{"\t\t\tif !found {", "\t\t\tif !found { missing = true"},
	{"\tthread_count = min(thread_count, total_test_count)", "\tif opts.threads > 0 {thread_count = opts.threads}; thread_count = min(thread_count, total_test_count)"},
	{"\t\tshared_random_seed := cast(u64)intrinsics.read_cycle_counter()", "\t\tshared_random_seed := opts.seed if opts.has_seed else cast(u64)intrinsics.read_cycle_counter()"},
	{"\t\t\t\t\tif it.pkg == pkg && it.name == name {", "\t\t\t\t\tif it.pkg == pkg && (it.name == name || name == \"*\") {"},
	{"\t\t\t\t\t\tbreak find_test_by_pkg_and_name", "\t\t\t\t\t\tif name != \"*\" {break find_test_by_pkg_and_name}"},
	{"import            \"core:path/slashpath\"", "import            \"core:path/slashpath\"; @(require) import \"core:sys/posix\"; when ODIN_OS == .Darwin {foreign import raven_system \"system:System\"; @(default_calling_convention=\"c\") foreign raven_system {@(link_name=\"atexit\") raven_atexit :: proc(f: proc \"c\" ()) -> i32 ---; @(link_name=\"_exit\") raven_exit :: proc(code: i32) -> ! ---; @(link_name=\"getpid\") raven_getpid :: proc() -> i32 ---}; raven_pid: i32; raven_early :: proc \"c\" () {if raven_pid == 0 || raven_pid != raven_getpid() {return}; runtime.stderr_write(transmute([]byte)string(\"raven: the test program ended before its selected tests finished\\n\")); raven_exit(1)}}; when ODIN_OS == .Darwin || ODIN_OS == .Linux {raven_hold :: proc(fd: int) -> bool {return posix.fcntl(posix.FD(fd), .SETFD, i32(posix.FD_CLOEXEC)) != -1}; raven_done :: proc(fd: int) {mark := [1]byte{1}; if fd > 0 && posix.write(posix.FD(fd), &mark[0], 1) != 1 {os.exit(1)}}} else {raven_hold :: proc(fd: int) -> bool {return false}; raven_done :: proc(fd: int) {}}"},
	{"\tsetup_signal_handler()\n", "\tsetup_signal_handler(); when ODIN_OS == .Darwin {if opts.complete {raven_pid = raven_getpid(); if raven_atexit(raven_early) != 0 {os.exit(1)}}}\n"},
	{"\treturn total_success_count == total_test_count\n", "\twhen ODIN_OS == .Darwin {raven_pid = 0}; raven_done(opts.done); return total_success_count == total_test_count\n"},
	{"\t\tfmt.wprintln(stdout, \"No tests to run.\")", "\t\tfmt.wprintln(stdout, \"No tests to run.\"); raven_done(opts.done)"},
}

// The result is owned by allocator. An incompatible runner returns empty text and no error.
patch_runner :: proc(source: string, allocator: mem.Allocator) -> (text: string, ok: bool, err: mem.Allocator_Error) {
	for pair in RUNNER_PATCH {
		if strings.count(source, pair.old) != 1 ||
		   strings.count(pair.old, "\n") != strings.count(pair.replacement, "\n") {return "", false, nil}
	}
	text_owned, clone_err := strings.clone(source, allocator)
	if clone_err != nil {return "", false, clone_err}
	for pair in RUNNER_PATCH {
		start := strings.index(text_owned, pair.old)
		if start < 0 {delete(text_owned, allocator); return "", false, nil}
		next, replace_err := strings.concatenate({text_owned[:start], pair.replacement, text_owned[start+len(pair.old):]}, allocator)
		delete(text_owned, allocator)
		if replace_err != nil {return "", false, replace_err}
		text_owned = next
	}
	return text_owned, true, nil
}
