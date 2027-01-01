#+build !windows
package reuse

import "core:fmt"
import "core:math/rand"
import "core:mem"
import "core:os"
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

@(private)
write_record_temp :: proc(dir: string, data: []byte, allocator: mem.Allocator) -> (string, Store_Error) {
	for _ in 0..<32 {
		name := fmt.tprintf(".new.%d.%016x", posix.getpid(), rand.uint64())
		path, err := strings.concatenate({dir, "/", name}, allocator)
		if err != nil {return "", .Out_Of_Memory}
		cp, c_err := strings.clone_to_cstring(path, allocator)
		if c_err != nil {
			delete(path, allocator)
			return "", .Out_Of_Memory
		}
		defer delete(cp, allocator)
		fd := posix.open(cp, {.WRONLY, .CREAT, .EXCL, .NOFOLLOW, .CLOEXEC}, posix.mode_t{.IRUSR, .IWUSR})
		if fd < 0 {
			exists := posix.errno() == .EEXIST
			delete(path, allocator)
			if exists {continue}
			return "", .Io
		}
		n := 0
		for n < len(data) {
			count := posix.write(fd, raw_data(data[n:]), uint(len(data))-uint(n))
			if count < 0 && posix.errno() == .EINTR {continue}
			if count <= 0 {break}
			n += int(count)
		}
		close_ok := posix.close(fd) == .OK
		if n != len(data) || !close_ok {
			posix.unlink(cp)
			delete(path, allocator)
			return "", .Io
		}
		return path, .None
	}
	return "", .Io
}

@(private)
remove_regular_record :: proc(path: string, allocator: mem.Allocator) -> Store_Error {
	cp, err := strings.clone_to_cstring(path, allocator)
	if err != nil {return .Out_Of_Memory}
	defer delete(cp, allocator)
	st: posix.stat_t
	if posix.lstat(cp, &st) != .OK {
		return .None if posix.errno() == .ENOENT || posix.errno() == .ENOTDIR else .Io
	}
	if !posix.S_ISREG(st.st_mode) {return .None}
	return .None if posix.unlink(cp) == .OK || posix.errno() == .ENOENT else .Io
}

@(private)
replace_record :: proc(temp, final: string, allocator: mem.Allocator) -> bool {
	cp, err := strings.clone_to_cstring(final, allocator)
	if err != nil {return false}
	defer delete(cp, allocator)
	st: posix.stat_t
	if posix.lstat(cp, &st) == .OK {
		if !posix.S_ISREG(st.st_mode) {return false}
	} else if posix.errno() != .ENOENT {
		return false
	}
	return os.rename(temp, final) == nil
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
