#+build !windows
package reuse

import "core:c"
import "core:crypto/sha2"
import "core:mem"
import "core:strings"
import "core:sys/posix"
import rule "rule"

foreign import libc "system:c"
@(private)
foreign libc {
	flock :: proc "c" (fd: posix.FD, operation: c.int) -> c.int ---
}

@(private)
lock_fd :: proc(path: string, shared, wait, create, inherit: bool, allocator: mem.Allocator) -> (File_Lock, Lock_Result) {
	cp, err := strings.clone_to_cstring(path, allocator)
	if err != nil {return 0, .Failed}
	defer delete(cp, allocator)
	flags := posix.O_Flags{.NOFOLLOW, .NONBLOCK, .CLOEXEC}
	if create {flags += {.CREAT, .RDWR}}
	fd := posix.open(cp, flags, posix.mode_t{.IRUSR, .IWUSR})
	for fd < 0 && posix.errno() == .EINTR {
		fd = posix.open(cp, flags, posix.mode_t{.IRUSR, .IWUSR})
	}
	if fd < 0 {return 0, .Failed}
	locked := false
	defer if !locked {posix.close(fd)}
	if fd >= posix.FD(max(i32)) {return 0, .Failed}
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || !posix.S_ISREG(st.st_mode) {return 0, .Failed}
	op := c.int(1 if shared else 2)
	if !wait {op |= 4}
	for flock(fd, op) != 0 {
		if posix.errno() == .EINTR {continue}
		return 0, .Busy if posix.errno() == .EWOULDBLOCK else .Failed
	}
	named: posix.stat_t
	if posix.lstat(cp, &named) != .OK || named.st_dev != st.st_dev || named.st_ino != st.st_ino {
		return 0, .Failed
	}
	lock := File_Lock(i32(fd)+1)
	if inherit && !lock_inherit(lock) {return 0, .Failed}
	locked = true
	return lock, .Locked
}

file_lock :: proc(path: string, shared, wait, inherit: bool, allocator: mem.Allocator) -> (File_Lock, Lock_Result) {
	return lock_fd(path, shared, wait, true, inherit, allocator)
}

file_unlock :: proc(lock: ^File_Lock) {
	if lock^ == 0 {return}
	posix.close(posix.FD(i32(lock^)-1))
	lock^ = 0
}

@(private)
lock_inherit :: proc(lock: File_Lock) -> bool {
	if lock == 0 {return false}
	for {
		if posix.fcntl(posix.FD(i32(lock)-1), .SETFD, c.int(0)) == 0 {return true}
		if posix.errno() != .EINTR {return false}
	}
}

@(private)
program_touch :: proc(lock: File_Lock) -> bool {
	return posix.futimens(posix.FD(i32(lock)-1), nil) == .OK
}

@(private)
program_mode :: proc(lock: File_Lock) -> bool {
	return posix.fchmod(posix.FD(i32(lock)-1), {.IRUSR, .IXUSR}) == .OK
}

@(private)
program_executable :: proc(lock: File_Lock) -> bool {
	st: posix.stat_t
	return posix.fstat(posix.FD(i32(lock)-1), &st) == .OK && .IXUSR in st.st_mode
}

@(private)
program_product :: proc(lock: File_Lock, name: string) -> rule.Product {
	fd := posix.FD(i32(lock)-1)
	before, after: posix.stat_t
	if posix.fstat(fd, &before) != .OK || before.st_size <= 0 {return {}}
	h: sha2.Context_256
	sha2.init_256(&h)
	sha2.update(&h, transmute([]byte)name)
	sha2.update(&h, {0})
	buf: [65536]byte
	offset: posix.off_t
	for offset < before.st_size {
		n := posix.pread(fd, &buf[0], uint(min(posix.off_t(len(buf)), before.st_size-offset)), offset)
		if n < 0 && posix.errno() == .EINTR {continue}
		if n <= 0 {return {}}
		sha2.update(&h, buf[:n])
		offset += posix.off_t(n)
	}
	if posix.fstat(fd, &after) != .OK || !rule.same_digest(stat_witness(before), stat_witness(after)) {return {}}
	return {finish_hash(&h), u64(offset)}
}

@(private)
program_size :: proc(lock: File_Lock) -> u64 {
	st: posix.stat_t
	if posix.fstat(posix.FD(i32(lock)-1), &st) != .OK || st.st_size <= 0 {return 0}
	return u64(st.st_size)
}

// lifetime: bytes borrow caller storage for the duration of the read.
@(private)
program_bytes :: proc(lock: File_Lock, name: string, bytes: []byte) -> rule.Product {
	fd := posix.FD(i32(lock)-1)
	before, after: posix.stat_t
	if posix.fstat(fd, &before) != .OK || before.st_size != posix.off_t(len(bytes)) {return {}}
	offset := 0
	for offset < len(bytes) {
		remaining := len(bytes)-offset
		n := posix.pread(fd, &bytes[offset], uint(remaining), posix.off_t(offset))
		if n < 0 && posix.errno() == .EINTR {continue}
		if n <= 0 {return {}}
		offset += int(n)
	}
	if posix.fstat(fd, &after) != .OK || !rule.same_digest(stat_witness(before), stat_witness(after)) {return {}}
	h: sha2.Context_256
	sha2.init_256(&h)
	sha2.update(&h, transmute([]byte)name)
	sha2.update(&h, {0})
	sha2.update(&h, bytes)
	return {finish_hash(&h), u64(offset)}
}
