#+build !windows
package reuse

import "core:fmt"
import "core:math/rand"
import "core:mem"
import "core:strings"
import "core:sys/posix"

@(private)
read_record :: proc(path: string, buf: []byte, allocator: mem.Allocator) -> (int, bool) {
	cp, err := strings.clone_to_cstring(path, allocator)
	if err != nil {return 0, false}
	defer delete(cp, allocator)
	fd := posix.open(cp, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 {return 0, false}
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || !posix.S_ISREG(st.st_mode) || st.st_size < 0 || st.st_size > posix.off_t(len(buf)) {
		posix.close(fd)
		return 0, false
	}
	n := 0
	for n < int(st.st_size) {
		chunk := buf[n:int(st.st_size)]
		count := posix.read(fd, raw_data(chunk), len(chunk))
		if count < 0 && posix.errno() == .EINTR {continue}
		if count <= 0 {break}
		n += int(count)
	}
	extra: byte
	extra_count := posix.read(fd, &extra, 1)
	for extra_count < 0 && posix.errno() == .EINTR {extra_count = posix.read(fd, &extra, 1)}
	closed := posix.close(fd) == .OK
	return n, closed && n == int(st.st_size) && extra_count == 0
}

// lifetime: fault belongs to the caller. The returned path belongs to allocator.
@(private)
write_record_temp :: proc(dir: string, data: []byte, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> (string, Store_Error) {
	for _ in 0..<32 {
		name := fmt.tprintf(".new.%d.%016x", posix.getpid(), rand.uint64())
		path, err := strings.concatenate({dir, "/", name}, allocator)
		if err != nil {
			set_program_fault(fault, "allocate record path in", dir, STORE_NOMEM)
			return "", .Out_Of_Memory
		}
		cp, c_err := strings.clone_to_cstring(path, allocator)
		if c_err != nil {
			set_program_fault(fault, "allocate record path for", path, STORE_NOMEM)
			delete(path, allocator)
			return "", .Out_Of_Memory
		}
		defer delete(cp, allocator)
		flags := posix.O_Flags{.WRONLY, .CREAT, .EXCL, .NOFOLLOW, .CLOEXEC}
		mode := posix.mode_t{.IRUSR, .IWUSR}
		fd := posix.open(cp, flags, mode)
		for fd < 0 && posix.errno() == .EINTR {fd = posix.open(cp, flags, mode)}
		if fd < 0 {
			code := posix.errno()
			if code != .EEXIST {set_program_fault(fault, "create record", path, i32(code))}
			delete(path, allocator)
			if code == .EEXIST {continue}
			return "", .Io
		}
		n := 0
		failed := false
		for n < len(data) {
			count := posix.write(fd, raw_data(data[n:]), uint(len(data))-uint(n))
			if count < 0 && posix.errno() == .EINTR {continue}
			if count <= 0 {
				set_program_fault(fault, "write record", path, i32(posix.errno()) if count < 0 else STORE_IO)
				failed = true
				break
			}
			n += int(count)
		}
		if posix.close(fd) != .OK && !failed {
			set_program_fault(fault, "close record", path, i32(posix.errno()))
			failed = true
		}
		if failed {
			posix.unlink(cp)
			delete(path, allocator)
			return "", .Io
		}
		return path, .None
	}
	set_program_fault(fault, "create unique record in", dir, i32(posix.Errno.EEXIST))
	return "", .Io
}

@(private)
remove_regular_record :: proc(path: string, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> Store_Error {
	cp, err := strings.clone_to_cstring(path, allocator)
	if err != nil {
		set_program_fault(fault, "allocate record path for", path, STORE_NOMEM)
		return .Out_Of_Memory
	}
	defer delete(cp, allocator)
	st: posix.stat_t
	if posix.lstat(cp, &st) != .OK {
		code := posix.errno()
		if code == .ENOENT || (code == .ENOTDIR && fault == nil) {return .None}
		set_program_fault(fault, "stat record", path, i32(code))
		return .Io
	}
	if !posix.S_ISREG(st.st_mode) {return .None}
	if posix.unlink(cp) == .OK || posix.errno() == .ENOENT {return .None}
	set_program_fault(fault, "remove record", path, i32(posix.errno()))
	return .Io
}

@(private)
replace_record :: proc(temp, final: string, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> bool {
	cp, err := strings.clone_to_cstring(final, allocator)
	if err != nil {
		set_program_fault(fault, "allocate record path for", final, STORE_NOMEM)
		return false
	}
	defer delete(cp, allocator)
	st: posix.stat_t
	if posix.lstat(cp, &st) == .OK {
		if !posix.S_ISREG(st.st_mode) {
			set_program_fault(fault, "replace record", final, i32(posix.Errno.EINVAL))
			return false
		}
	} else if code := posix.errno(); code != .ENOENT {
		set_program_fault(fault, "stat record", final, i32(code))
		return false
	}
	code := store_rename(temp, final, allocator)
	if code == 0 {return true}
	set_program_fault(fault, "rename record", final, code)
	return false
}

// An absent directory counts as empty for a read-only listing.
private_directory :: proc(path: string, create: bool, allocator: mem.Allocator) -> bool {
	cp, err := strings.clone_to_cstring(path, allocator)
	if err != nil {return false}
	defer delete(cp, allocator)
	st: posix.stat_t
	if posix.lstat(cp, &st) != .OK {
		if posix.errno() != .ENOENT {return false}
		if !create {return true}
		if posix.mkdir(cp, {.IRUSR, .IWUSR, .IXUSR}) != .OK && posix.errno() != .EEXIST {return false}
		if posix.lstat(cp, &st) != .OK {return false}
	}
	return posix.S_ISDIR(st.st_mode) && st.st_uid == posix.geteuid() &&
	       .IWGRP not_in st.st_mode && .IWOTH not_in st.st_mode
}
