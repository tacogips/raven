#+build !windows
package main

import "core:fmt"
import "core:strings"
import "core:sys/posix"

// INT, TERM and HUP wait while temporaries exist, so only SIGKILL can leave one.
block_signals :: proc() -> (old: posix.sigset_t) {
	set: posix.sigset_t
	posix.sigemptyset(&set)
	posix.sigaddset(&set, .SIGINT)
	posix.sigaddset(&set, .SIGTERM)
	posix.sigaddset(&set, .SIGHUP)
	posix.sigprocmask(.BLOCK, &set, &old)
	return
}

restore_signals :: proc(old: posix.sigset_t) {
	old := old
	posix.sigprocmask(.SETMASK, &old, nil)
}

cstr :: proc(s: string) -> cstring {
	return strings.clone_to_cstring(s)
}

// The whole text is written; short writes and EINTR are retried.
write_all :: proc(fd: posix.FD, data: string) -> int {
	rest := transmute([]byte)data
	for len(rest) > 0 {
		n := posix.write(fd, raw_data(rest), len(rest))
		if n < 0 {
			if posix.errno() == .EINTR {continue}
			return last_errno()
		}
		if n == 0 {return int(posix_errno_value(.EIO))}
		rest = rest[n:]
	}
	return 0
}

// Reads a whole file; the error text is that of Python's open().
read_file :: proc(path: string) -> (data: []byte, err: Text_Error) {
	fd := posix.open(cstr(path), {.CLOEXEC})
	if fd < 0 {return nil, os_error(last_errno(), path)}
	defer posix.close(fd)
	info: posix.stat_t
	if posix.fstat(fd, &info) != .OK {return nil, os_error(last_errno(), path)}
	if posix.S_ISDIR(info.st_mode) {return nil, os_error(int(posix_errno_value(.EISDIR)), path)}
	buffer := make([dynamic]byte, 0, max(int(info.st_size), 0) + 1)
	chunk: [65536]byte
	for {
		n := posix.read(fd, &chunk[0], len(chunk))
		if n < 0 {
			if posix.errno() == .EINTR {continue}
			return nil, os_error(last_errno(), path)
		}
		if n == 0 {break}
		append(&buffer, ..chunk[:n])
	}
	return buffer[:], {} // safety: never deleted; the arena of the command owns it
}

// The file a destination link names: the link stays and its target changes.
follow_links :: proc(path: string) -> (string, int) {
	current := path
	for _ in 0 ..< 40 {
		info: posix.stat_t
		if posix.lstat(cstr(current), &info) != .OK || !posix.S_ISLNK(info.st_mode) {
			return current, 0
		}
		buffer: [4096]byte
		n := posix.readlink(cstr(current), &buffer[0], len(buffer))
		if n < 0 {return current, last_errno()}
		target := strings.clone(string(buffer[:n]))
		if !strings.has_prefix(target, "/") && strings.contains_rune(current, '/') {
			target = join_path(dirname(current), target)
		}
		current = target
	}
	return current, int(posix_errno_value(.ELOOP))
}

temporary_name :: proc(path: string, index := 0) -> string {
	slash := strings.last_index_byte(path, '/')
	name := path[slash + 1:]
	if len(name) > 190 {name = name[:190]}
	return fmt.aprintf("%s.%s.raven-%d-%d", path[:slash + 1], name, int(posix.getpid()), index)
}

// Atomically rename without replacing any existing entry.
rename_exclusive :: proc(source, destination: string) -> Text_Error {
	if code := rename_exclusive_errno(cstr(source), cstr(destination)); code != 0 {
		return os_error(code, destination)
	}
	return {}
}

// Writes a complete temporary beside path. On failure nothing remains. Allocates nothing.
write_temporary :: proc(temporary: cstring, data: string, mode: posix.mode_t, keep_mode: bool) -> int {
	fd := posix.open(temporary, {.WRONLY, .CREAT, .EXCL, .NOFOLLOW, .CLOEXEC}, mode)
	if fd < 0 {return last_errno()}
	code := 0
	if keep_mode && posix.fchmod(fd, mode) != .OK {code = last_errno()}
	if code == 0 {code = write_all(fd, data)}
	if posix.close(fd) != .OK && code == 0 {code = last_errno()}
	if code != 0 {posix.unlink(temporary)}
	return code
}

Staged :: struct {
	target, temporary: cstring,
	path, data:        string,
	mode:              posix.mode_t,
	keep_mode:         bool,
	direct:            bool, // a device or FIFO is written in place
	device, inode:     u64,
}

// Only called for a regular file of the expected size. If it cannot be read,
// or its parent cannot take a temporary, let publication report its usual result.
already_published :: proc(path, data: string) -> bool {
	if posix.access(cstr(dirname(path)), {.W_OK, .X_OK}) != .OK {return false}
	current, err := read_file(path)
	return err.kind == "" && string(current) == data
}

// Every temporary first, then the renames, in order. The error names the destination.
// Nothing is allocated while a temporary exists: the fatal allocator ends the process
// at once, which would leave it, or one renamed file of a pair.
publish_files :: proc(files: []Output_File, skip_identical := false) -> Text_Error {
	staged := make([]Staged, len(files))
	count := 0
	for file, i in files {
		target, link_error := follow_links(file.path)
		if link_error != 0 {return os_error(link_error, file.path)}
		s := &staged[count]
		s^ = Staged{target = cstr(target), path = file.path, data = file.data}
		info: posix.stat_t
		exists := posix.stat(s.target, &info) == .OK
		if exists && posix.S_ISDIR(info.st_mode) {return os_error(int(posix_errno_value(.EISDIR)), file.path)}
		if exists && posix.access(s.target, {.W_OK}) != .OK {return os_error(last_errno(), file.path)}
		if file.path == "" {return os_error(int(posix_errno_value(.ENOENT)), file.path)}
		if exists && !posix.S_ISREG(info.st_mode) {
			s.direct = true
			count += 1
			continue
		}
		if skip_identical && exists {
			s.device, s.inode = u64(info.st_dev), u64(info.st_ino)
			aliased := false
			for prior in staged[:count] {
				if prior.device == s.device && prior.inode == s.inode {aliased = true; break}
			}
			// An earlier rename may change what a later output path refers to.
			if !aliased && info.st_size == posix.off_t(len(file.data)) && already_published(target, file.data) {continue}
		}
		s.temporary = cstr(temporary_name(target, i))
		s.mode = posix.mode_t{.IRUSR, .IWUSR, .IRGRP, .IWGRP, .IROTH, .IWOTH}
		s.keep_mode = exists
		if exists {s.mode = info.st_mode - posix.S_IFMT}
		count += 1
	}
	if count == 0 {return {}}
	staged = staged[:count]
	old := block_signals()
	defer restore_signals(old)
	ready, published, code, failed := 0, 0, 0, 0
	for s, i in staged {
		if !s.direct {code = write_temporary(s.temporary, s.data, s.mode, s.keep_mode)}
		if code != 0 {
			failed = i
			break
		}
		ready = i + 1
	}
	if code == 0 {
		for s, i in staged {
			if s.direct {
				fd := posix.open(s.target, {.WRONLY, .CLOEXEC})
				if fd < 0 {
					code = last_errno()
				} else {
					code = write_all(fd, s.data)
					if posix.close(fd) != .OK && code == 0 {code = last_errno()}
				}
			} else if posix.rename(s.temporary, s.target) != 0 {
				code = last_errno()
			}
			if code != 0 {
				failed = i
				break
			}
			published += 1
		}
	}
	for s, i in staged {
		if i >= published && i < ready && !s.direct {posix.unlink(s.temporary)}
	}
	if code != 0 {return os_error(code, staged[failed].path)}
	return {}
}

// Creates path with the complete data; fails when any entry exists there.
publish_exclusive :: proc(path: string, data: []byte) -> Text_Error {
	info: posix.stat_t
	if path == "" {return os_error(int(posix_errno_value(.ENOENT)), path)}
	destination := cstr(path)
	if posix.lstat(destination, &info) == .OK {return os_error(int(posix_errno_value(.EEXIST)), path)}
	if strings.has_suffix(path, "/") {return os_error(int(posix_errno_value(.EISDIR)), path)}
	temporary := cstr(temporary_name(path))
	old := block_signals()
	defer restore_signals(old)
	mode := posix.mode_t{.IRUSR, .IWUSR, .IRGRP, .IWGRP, .IROTH, .IWOTH}
	code := write_temporary(temporary, string(data), mode, false)
	if code != 0 {return os_error(code, path)}
	code = rename_exclusive_errno(temporary, destination)
	if code == int(posix_errno_value(.ENOTSUP)) || code == int(posix_errno_value(.EINVAL)) {
		code = 0
		if posix.link(temporary, destination) != .OK {code = last_errno()}
		posix.unlink(temporary)
	}
	if code != 0 {
		posix.unlink(temporary)
		return os_error(code, path)
	}
	return {}
}

// Truncates and writes, for scratch files that only one process reads.
write_in_place :: proc(path, data: string) -> Text_Error {
	fd := posix.open(cstr(path), {.WRONLY, .CREAT, .TRUNC, .CLOEXEC}, posix.mode_t{.IRUSR, .IWUSR, .IRGRP, .IWGRP, .IROTH, .IWOTH})
	if fd < 0 {return os_error(last_errno(), path)}
	code := write_all(fd, data)
	if posix.close(fd) != .OK && code == 0 {code = last_errno()}
	if code != 0 {return os_error(code, path)}
	return {}
}
