#+build !windows
package main

import "core:os"
import "core:sys/posix"

foreign import veil_libc "system:c"

@(default_calling_convention = "c")
foreign veil_libc {
	@(link_name = "flock")
	veil_flock :: proc(fd: posix.FD, operation: i32) -> i32 ---
}

Veil_Lock :: distinct posix.FD

// Keep the same open file description in Quint. If Raven is killed while
// Quint writes the installation, the next install or clean still waits.
veil_lock :: proc(path: string, exclusive, create, wait: bool) -> (Veil_Lock, bool) {
	flags := posix.O_Flags{.NOFOLLOW, .NONBLOCK}
	mode := posix.mode_t{}
	if create {
		flags += {.CREAT, .RDWR}
		mode = {.IRUSR, .IWUSR}
	}
	fd := posix.open(cstr(path), flags, mode)
	if fd < 0 {return -1, false}
	stat: posix.stat_t
	if posix.fstat(fd, &stat) != .OK || !posix.S_ISREG(stat.st_mode) {
		posix.close(fd)
		return -1, false
	}
	SHARED, EXCLUSIVE, NONBLOCK :: 1, 2, 4
	op: i32 = EXCLUSIVE if exclusive else SHARED
	for {
		if veil_flock(fd, op | NONBLOCK) == 0 {return Veil_Lock(fd), true}
		if posix.errno() == .EINTR {continue}
		if !wait || posix.errno() != .EAGAIN {break}
		os.write_string(os.stderr, "raven: waiting for another raven veil command\n")
		for {
			if veil_flock(fd, op) == 0 {return Veil_Lock(fd), true}
			if posix.errno() != .EINTR {break}
		}
		break
	}
	posix.close(fd)
	return -1, false
}

veil_unlock :: proc(lock: Veil_Lock) {
	posix.close(posix.FD(lock))
}

