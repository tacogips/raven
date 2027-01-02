#+build !windows
package main

import "base:intrinsics"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

@(private = "file")
LIMIT_SIGNALS := [3]posix.Signal{.SIGINT, .SIGTERM, .SIGHUP}

@(private = "file")
limited_groups: [64]posix.pid_t

@(private = "file")
limited_actions: [len(LIMIT_SIGNALS)]posix.sigaction_t

limited_command :: proc(raven: string, seconds: int, argv: []string) -> []string {
	command, err := make([]string, len(argv) + 3)
	if err != nil {return nil}
	command[0], command[1], command[2] = raven, "exec-limited", fmt.aprint(seconds)
	if command[2] == "" {return nil}
	copy(command[3:], argv)
	return command
}

cmd_exec_limited :: proc(args: []string) -> int {
	if len(args) < 2 {return fail(EXIT_USAGE, "exec-limited requires seconds and a program")}
	seconds, ok := strconv.parse_u64(args[0], 10)
	if !ok || seconds == 0 || seconds > u64(max(posix.rlim_t)) - 5 {
		return fail(EXIT_USAGE, "invalid exec-limited processor time")
	}
	if posix.setpgid(0, 0) != .OK {return fail(126, "cannot create verification process group: %v", posix.errno())}
	cpu: posix.rlimit
	if posix.getrlimit(.CPU, &cpu) != .OK {return fail(126, "cannot read processor limit: %v", posix.errno())}
	cpu.rlim_cur = min(cpu.rlim_cur, posix.rlim_t(seconds))
	cpu.rlim_max = min(cpu.rlim_max, posix.rlim_t(seconds + 5))
	if posix.setrlimit(.CPU, &cpu) != .OK {return fail(126, "cannot set processor limit: %v", posix.errno())}

	argv, err := make([]cstring, len(args))
	if err != nil {return fail(126, "cannot allocate limited command")}
	for arg, i in args[1:] {
		if strings.contains_rune(arg, 0) {return fail(EXIT_USAGE, "NUL in limited command")}
		item, copy_err := strings.clone_to_cstring(arg)
		if copy_err != nil {return fail(126, "cannot allocate limited command operand")}
		argv[i] = item
	}
	held: posix.sigset_t
	posix.sigemptyset(&held)
	for signal in LIMIT_SIGNALS {posix.sigaddset(&held, signal)}
	if posix.sigprocmask(.UNBLOCK, &held, nil) != .OK {
		return fail(126, "cannot unblock verification signals")
	}
	// lifetime: argv and its operands belong to the command arena until execvp.
	posix.execvp(argv[0], raw_data(argv))
	return fail(126, "cannot exec %s: %v", args[1], posix.errno())
}

@(private = "file")
group_signal :: proc "c" (signal: posix.Signal) {
	// Only atomics and async-signal-safe POSIX calls. No Odin context is needed.
	for i in 0..<len(limited_groups) {
		pid := intrinsics.atomic_load(&limited_groups[i])
		if pid > 0 {
			posix.kill(-pid, .SIGKILL)
			posix.kill(pid, .SIGKILL)
			posix.kill(-pid, .SIGKILL)
		}
	}
	// RESETHAND has already restored the default disposition.
	posix.kill(posix.getpid(), signal)
}

group_signals :: proc() -> bool {
	before := block_signals()
	defer restore_signals(before)
	action := posix.sigaction_t{sa_handler = group_signal, sa_flags = {.RESETHAND}}
	posix.sigemptyset(&action.sa_mask)
	for signal in LIMIT_SIGNALS {posix.sigaddset(&action.sa_mask, signal)}
	installed := 0
	for signal, i in LIMIT_SIGNALS {
		if posix.sigaction(signal, nil, &limited_actions[i]) != .OK {break}
		if limited_actions[i].sa_handler != auto_cast posix.SIG_IGN &&
		   posix.sigaction(signal, &action, nil) != .OK {break}
		installed += 1
	}
	if installed == len(LIMIT_SIGNALS) {return true}
	for i in 0..<installed {posix.sigaction(LIMIT_SIGNALS[i], &limited_actions[i], nil)}
	return false
}

group_signals_end :: proc() {
	before := block_signals()
	defer restore_signals(before)
	for i in 0..<len(limited_groups) {
		pid := intrinsics.atomic_load(&limited_groups[i])
		if pid == 0 {continue}
		group_end(pid)
		status: i32
		for posix.waitpid(pid, &status, {}) < 0 {
			if posix.errno() != .EINTR {break}
		}
		intrinsics.atomic_store(&limited_groups[i], 0)
	}
	for signal, i in LIMIT_SIGNALS {posix.sigaction(signal, &limited_actions[i], nil)}
}

group_add :: proc(pid: posix.pid_t) -> bool {
	for i in 0..<len(limited_groups) {
		if intrinsics.atomic_load(&limited_groups[i]) == 0 {
			intrinsics.atomic_store(&limited_groups[i], pid)
			return true
		}
	}
	return false
}

group_end :: proc(pid: posix.pid_t, leader_alive := true) {
	if leader_alive {posix.kill(pid, .SIGKILL)}
	posix.kill(-pid, .SIGKILL)
}

group_remove :: proc(pid: posix.pid_t) {
	for i in 0..<len(limited_groups) {
		if intrinsics.atomic_load(&limited_groups[i]) == pid {
			intrinsics.atomic_store(&limited_groups[i], 0)
			return
		}
	}
}
