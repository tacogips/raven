#+build !windows
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
@(require) import "core:sys/linux"
import "core:time"
import "../reuse"

odin_compile_slot :: proc(slots: int) -> (reuse.File_Lock, bool) {
	if slots == 0 {return 0, true}
	dir := os.get_env_alloc("RAVEN_COMPILE_SLOT_DIR", context.allocator)
	if dir == "" {
		home, known := expand_user_text("~")
		if known {dir = join_path(home, ".cache/raven/compile-slots")}
	}
	if !is_absolute(dir) || (os.make_directory_all(dir) != nil && !os.is_directory(dir)) {
		fail(1, "cannot use compilation slot directory %s", dir)
		return 0, false
	}
	waited := false
	for {
		for i in 0..<slots {
			path := fmt.tprintf("%s/slot.%d", dir, i)
			lock, status := reuse.file_lock(path, false, false, true, context.allocator)
			if status == .Locked {return lock, true}
			if status == .Failed {fail(1, "cannot lock %s", path); return 0, false}
		}
		if !waited && posix.isatty(2) {
			fmt.eprintfln("raven: waiting for one of %d compilations", slots)
			waited = true
		}
		time.sleep(50*time.Millisecond)
	}
}

odin_exec_program :: proc(p: reuse.Program, args: []string, complete := false) -> int {
	when ODIN_OS == .Linux {
		if complete {return supervise(p.path, args, p)}
	}
	argument_count := len(args)
	when ODIN_OS == .Darwin {if complete {argument_count += 1}}
	argv, err := make([]cstring, argument_count+2, context.allocator)
	if err != nil {out_of_memory()}
	path, path_err := strings.clone_to_cstring(p.path, context.allocator)
	if path_err != nil {out_of_memory()}
	argv[0] = path
	for arg, i in args {
		item, item_err := strings.clone_to_cstring(arg, context.allocator)
		if item_err != nil {out_of_memory()}
		argv[i+1] = item
	}
	when ODIN_OS == .Darwin {if complete {argv[len(args)+1] = "-complete"}}
	if !reuse.program_inherit(p) {return fail(126, "cannot inherit shared lock on %s", p.path)}
	posix.execve(path, raw_data(argv), posix.environ)
	return fail(126, "cannot execute %s: %v", p.path, posix.errno())
}

build_odin_destination :: proc(path, store: string) -> string {
	dir, name := os.split_path(path)
	if name == "" || name == "." || name == ".." {return ""}
	resolved, err := os.get_absolute_path(dir, context.allocator)
	if err != nil {return ""}
	root, root_err := os.get_absolute_path(path_parent(store), context.allocator)
	if root_err != nil {return ""}
	target := join_path(resolved, name)
	if path_is_relative_to(target, join_path(root, "program-store")) {return ""}
	real_store, store_err := os.get_absolute_path(store, context.allocator)
	if store_err == nil && path_is_relative_to(target, real_store) {return ""}
	return target
}

copy_odin_program :: proc(p: reuse.Program, destination: string) -> bool {
	parent, name := os.split_path(destination)
	temp, err := os.make_directory_temp(parent, fmt.tprintf("%s.new.%d.", name, os.get_pid()), context.allocator)
	if err != nil {return false}
	defer os.remove_all(temp)
	staged := join_path(temp, name)
	if os.copy_file(staged, p.path) != nil ||
	   os.chmod(staged, {.Read_User, .Write_User, .Execute_User, .Read_Group, .Execute_Group, .Read_Other, .Execute_Other}) != nil {
		return false
	}
	when ODIN_OS == .Darwin {
		source := fmt.aprintf("%s.dSYM", p.path)
		if os.is_directory(source) {
			next := join_path(temp, "debug")
			old := join_path(temp, "previous")
			dest := fmt.aprintf("%s.dSYM", destination)
			if !copy_odin_symbols(source, next) {return false}
			had_old := os.rename(dest, old)
			if had_old != nil && had_old != .Not_Exist {return false}
			if os.rename(next, dest) != nil {
				if had_old == nil {os.rename(old, dest)}
				return false
			}
			if os.rename(staged, destination) != nil {
				os.rename(dest, next)
				if had_old == nil {os.rename(old, dest)}
				return false
			}
			return true
		}
	}
	return os.rename(staged, destination) == nil
}

@(private)
copy_odin_symbols :: proc(source, destination: string) -> bool {
	if os.make_directory(destination) != nil {return false}
	entries, err := os.read_directory_by_path(source, -1, context.allocator)
	if err != nil {return false}
	defer os.file_info_slice_delete(entries, context.allocator)
	for entry in entries {
		from, to := join_path(source, entry.name), join_path(destination, entry.name)
		#partial switch entry.type {
		case .Regular: if os.copy_file(to, from) != nil {return false}
		case .Directory: if !copy_odin_symbols(from, to) {return false}
		case: return false
		}
	}
	return true
}

// One child per invocation. The parent sets and clears this with the forwarded signals blocked.
@(private = "file")
raven_test_child: posix.pid_t

// lifetime: info belongs to the kernel for the duration of this signal callback.
@(private = "file")
raven_forward_test_signal :: proc "c" (signal: posix.Signal, info: ^posix.siginfo_t, _: rawptr) {
	// Group-directed terminal signals already reach the child.
	if info.si_pid != 0 && raven_test_child > 0 {posix.kill(raven_test_child, signal)}
}

@(private = "file")
test_signals := [3]posix.Signal{.SIGINT, .SIGTERM, .SIGHUP}

@(private = "file")
restore_test_signals :: proc(mask: ^posix.sigset_t, actions: []posix.sigaction_t) {
	// lifetime: the caller owns the mask and saved actions until restoration returns.
	for &action, i in actions {posix.sigaction(test_signals[i], &action, nil)}
	posix.sigprocmask(.SETMASK, mask, nil)
}

supervise :: proc(path: string, arguments: []string, program: reuse.Program = {}) -> int {
	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK {return fail(126, "cannot create test completion pipe: %v", posix.errno())}
	defer if posix.close(fds[0]) != .OK {fmt.eprintfln("raven: cannot close test completion pipe: %v", posix.errno())}
	defer if fds[1] >= 0 {posix.close(fds[1])}
	if fds[1] < 3 || posix.fcntl(fds[0], .SETFD, i32(posix.FD_CLOEXEC)) == -1 ||
	   posix.fcntl(fds[0], .SETFL, posix.O_Flags{.NONBLOCK}) == -1 {
		return fail(126, "cannot set up test completion pipe")
	}
	argv, alloc_err := make([]cstring, len(arguments)+3)
	if alloc_err != nil {out_of_memory()}
	defer delete(argv)
	executable, path_err := strings.clone_to_cstring(path)
	if path_err != nil {out_of_memory()}
	argv[0] = executable
	defer delete(executable)
	for a, i in arguments {
		item, err := strings.clone_to_cstring(a)
		if err != nil {out_of_memory()}
		argv[i+1] = item
	}
	completion := fmt.caprintf("-complete:%d", i32(fds[1]))
	if completion == nil {out_of_memory()}
	argv[len(arguments)+1] = completion
	defer for item in argv[1:len(argv)-1] {delete(item)}
	if program.path != "" && !reuse.program_inherit(program) {return fail(126, "cannot inherit shared lock on %s", path)}

	held, before: posix.sigset_t
	posix.sigemptyset(&held)
	for signal in test_signals {posix.sigaddset(&held, signal)}
	if posix.sigprocmask(.BLOCK, &held, &before) != .OK {return fail(126, "cannot block test signals")}
	action := posix.sigaction_t{sa_flags = {.SIGINFO, .RESTART}, sa_sigaction = raven_forward_test_signal}
	saved: [len(test_signals)]posix.sigaction_t
	for signal, i in test_signals {
		if posix.sigaction(signal, &action, &saved[i]) != .OK {
			restore_test_signals(&before, saved[:i])
			return fail(126, "cannot install test signal handlers")
		}
	}
	parent := posix.getpid()
	child := posix.fork()
	switch child {
	case -1:
		restore_test_signals(&before, saved[:])
		return fail(126, "cannot fork %s", path)
	case 0:
		when ODIN_OS == .Linux {
			PR_SET_PDEATHSIG :: 1
			if linux.prctl(PR_SET_PDEATHSIG, uint(linux.Signal.SIGKILL), 0, 0, 0) != .NONE {posix._exit(126)}
		}
		if posix.getppid() != parent {posix._exit(126)}
		// execve resets caught dispositions. Restore them before unblocking too.
		restore_test_signals(&before, saved[:])
		posix.execve(executable, raw_data(argv), posix.environ)
		posix._exit(126)
	}
	close_ok := posix.close(fds[1]) == .OK
	fds[1] = -1
	raven_test_child = child
	unblocked := posix.sigprocmask(.SETMASK, &before, nil) == .OK
	if !unblocked || !close_ok {posix.kill(child, .SIGKILL)}
	status: i32
	waited := false
	for {
		if posix.waitpid(child, &status, {}) == child {waited = true; break}
		if posix.errno() != .EINTR {break}
	}
	posix.sigprocmask(.BLOCK, &held, nil)
	raven_test_child = 0
	restore_test_signals(&before, saved[:])
	if !waited || !unblocked || !close_ok {return fail(126, "cannot supervise %s", path)}
	if posix.WIFSIGNALED(status) {return 128 + int(posix.WTERMSIG(status))}
	if code := int(posix.WEXITSTATUS(status)); code != 0 {return code}

	// A helper process can still hold the other end. Never wait for end of file.
	mark: [1]byte
	for {
		n := posix.read(fds[0], &mark[0], 1)
		if n == 1 && mark[0] == 1 {return 0}
		if n >= 0 || posix.errno() != .EINTR {break}
	}
	return fail(1, "the test program ended before its selected tests finished")
}
