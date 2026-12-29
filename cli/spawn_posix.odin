#+build !windows
package main

import "core:os"
import "core:sys/posix"

errno_value_missing :: proc() -> int {return int(posix_errno_value(.ENOENT))}
errno_value_denied :: proc() -> int {return int(posix_errno_value(.EACCES))}

// Runs argv with env (nil: inherited), drains both streams together and reaps the child.
run_captured :: proc(argv: []string, env: []string = nil) -> (result: Captured, err: Text_Error) {
	export_output()
	path_value := os.get_env_alloc("PATH", context.allocator)
	if env != nil {
		for entry in env {
			if len(entry) >= 5 && entry[:5] == "PATH=" {path_value = entry[5:]}
		}
	}
	program, missing := resolve_program(argv[0], path_value)
	if missing != 0 {return {}, os_error(missing, argv[0])}
	out_read, out_write, out_err := os.pipe()
	if out_err != nil {return {}, os_error(errno_of(out_err), argv[0])}
	err_read, err_write, err_err := os.pipe()
	if err_err != nil {
		os.close(out_read)
		os.close(out_write)
		return {}, os_error(errno_of(err_err), argv[0])
	}
	readers := [2]^os.File{out_read, err_read}
	closed := [2]bool{}
	close_reader :: proc(readers: ^[2]^os.File, closed: ^[2]bool, i: int) {
		if !closed[i] {
			os.close(readers[i])
			closed[i] = true
		}
	}
	defer {
		close_reader(&readers, &closed, 0)
		close_reader(&readers, &closed, 1)
	}
	command := make([]string, len(argv))
	copy(command, argv)
	command[0] = program
	process, start_err := os.process_start({command = command, env = env, stdin = os.stdin, stdout = out_write, stderr = err_write})
	os.close(out_write)
	os.close(err_write)
	if start_err != nil {return {}, os_error(errno_of(start_err), argv[0])}
	when ODIN_OS == .Linux {
		defer if process.handle != max(uintptr) {
			posix.close(posix.FD(process.handle))
		}
	}

	streams: [2][dynamic]byte
	polled := [2]posix.pollfd {
		{fd = posix.FD(os.fd(out_read)), events = {.IN}},
		{fd = posix.FD(os.fd(err_read)), events = {.IN}},
	}
	open_streams := 2
	io_errno := 0
	chunk: [65536]byte
	drain: for open_streams > 0 {
		if posix.poll(&polled[0], 2, -1) < 0 {
			if posix.errno() == .EINTR {continue}
			if io_errno == 0 {io_errno = last_errno()}
			break drain
		}
		for &p, i in polled {
			if p.fd < 0 || p.revents == {} {continue}
			n := posix.read(p.fd, &chunk[0], len(chunk))
			if n > 0 {
				append(&streams[i], ..chunk[:n])
				continue
			}
			if n < 0 {
				if posix.errno() == .EINTR {continue}
				if io_errno == 0 {io_errno = last_errno()}
			}
			close_reader(&readers, &closed, i)
			p.fd = -1
			open_streams -= 1
		}
	}
	// Close any remaining pipe readers before waitpid so the child cannot block on a full pipe.
	close_reader(&readers, &closed, 0)
	close_reader(&readers, &closed, 1)
	status: i32
	for {
		waited := posix.waitpid(posix.pid_t(process.pid), &status, {})
		if waited == posix.pid_t(process.pid) {break}
		if waited == -1 && posix.errno() == .EINTR {continue}
		return {}, os_error(last_errno(), argv[0])
	}
	if io_errno != 0 {return {}, os_error(io_errno, argv[0])}
	result.stdout, result.stderr = streams[0][:], streams[1][:]
	result.status = -int(posix.WTERMSIG(status)) if posix.WIFSIGNALED(status) else int(posix.WEXITSTATUS(status))
	return result, {}
}
