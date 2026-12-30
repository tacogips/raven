#+build !windows
package main

import "core:c"
import "core:sys/posix"

when ODIN_OS == .Darwin {
	foreign import init_libc "system:System"
} else {
	foreign import init_libc "system:c"
}

foreign init_libc {
	@(private = "file", link_name = "flock")
	init_flock :: proc(fd, operation: c.int) -> c.int ---
}

@(private)
lock_init_project :: proc() -> (posix.FD, string) {
	fd := posix.open(".", {.DIRECTORY, .CLOEXEC})
	if fd < 0 {return -1, errno_text(last_errno())}

	LOCK_EX :: c.int(2)
	for {
		if init_flock(c.int(fd), LOCK_EX) == 0 {return fd, ""}
		err := posix.errno()
		if err == .EINTR {continue}
		posix.close(fd)
		return -1, errno_text(int(err))
	}
}

@(private)
unlock_init_project :: proc(fd: posix.FD) {
	posix.close(fd)
}
