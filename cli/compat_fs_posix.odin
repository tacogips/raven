#+build !windows
package main

import "core:os"
import "core:strings"
import "core:sys/posix"

entry_of :: proc(info: posix.stat_t) -> Entry_Stat {
	mode := info.st_mode
	kind: Entry_Kind
	switch {
	case posix.S_ISDIR(mode):
		kind = .Directory
	case posix.S_ISREG(mode):
		kind = .Regular
	case posix.S_ISLNK(mode):
		kind = .Symlink
	case posix.S_ISFIFO(mode):
		kind = .Fifo
	case:
		kind = .Other
	}
	return Entry_Stat{kind, u32(transmute(posix._mode_t)mode), u64(info.st_dev), u64(info.st_ino)}
}

stat_entry :: proc(path: string, follow: bool) -> (info: Entry_Stat, errno: int) {
	buffer: posix.stat_t
	name := cstr(path)
	result := posix.stat(name, &buffer) if follow else posix.lstat(name, &buffer)
	if result != .OK {return {}, last_errno()}
	return entry_of(buffer), 0
}

is_ignored_errno :: proc(errno: int) -> bool {
	#partial switch posix_errno(errno) {
	case .ENOENT, .ENOTDIR, .EBADF, .ELOOP:
		return true
	}
	return false
}

is_missing_errno :: proc(errno: int) -> bool {
	return posix_errno(errno) == .ENOENT
}

is_exists_errno :: proc(errno: int) -> bool {
	return posix_errno(errno) == .EEXIST
}

errno_not_directory :: proc() -> int {return int(posix_errno_value(.ENOTDIR))}
errno_cross_device :: proc() -> int {return int(posix_errno_value(.EXDEV))}

read_link :: proc(path: string) -> (target: string, errno: int) {
	buffer: [8192]byte
	n := posix.readlink(cstr(path), &buffer[0], len(buffer))
	if n < 0 {return "", last_errno()}
	return strings.clone(string(buffer[:n])), 0
}

current_directory :: proc(x: ^Attempt) -> (path: string, ok: bool) {
	buffer: [8192]byte
	if posix.getcwd(&buffer[0], len(buffer)) == nil {
		return "", raise(x, os_error(last_errno(), "."))
	}
	return strings.clone_from_cstring(cstring(&buffer[0])), true
}

home_directory :: proc() -> (string, bool) {
	if value, set := os.lookup_env_alloc("HOME", context.allocator); set {return value, true}
	entry := posix.getpwuid(posix.getuid())
	if entry == nil {return "", false}
	return strings.clone_from_cstring(entry.pw_dir), true
}

user_directory :: proc(name: string) -> (string, bool) {
	entry := posix.getpwnam(cstr(name))
	if entry == nil {return "", false}
	return strings.clone_from_cstring(entry.pw_dir), true
}

make_dir :: proc(path: string) -> Text_Error {
	all := posix.mode_t{.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
	if posix.mkdir(cstr(path), all) != .OK {return os_error(last_errno(), path)}
	return {}
}

make_link :: proc(target, path: string) -> Text_Error {
	if posix.symlink(cstr(target), cstr(path)) != .OK {return os_error(last_errno(), target, path)}
	return {}
}

remove_dir :: proc(path: string) -> Text_Error {
	if posix.rmdir(cstr(path)) != .OK {return os_error(last_errno(), path)}
	return {}
}

remove_file :: proc(path: string) -> Text_Error {
	if posix.unlink(cstr(path)) != .OK {return os_error(last_errno(), path)}
	return {}
}

// The names of a directory in the order the file system gives them.
list_directory :: proc(path: string) -> (names: []string, err: Text_Error) {
	dir := posix.opendir(cstr(path))
	if dir == nil {return nil, os_error(last_errno(), path)}
	defer posix.closedir(dir)
	return read_names(dir, path)
}

read_names :: proc(dir: posix.DIR, path: string) -> (names: []string, err: Text_Error) {
	list := make([dynamic]string)
	for {
		posix.set_errno(.NONE)
		entry := posix.readdir(dir)
		if entry == nil {
			if posix.errno() != .NONE {return nil, os_error(last_errno(), path)}
			break
		}
		name := string(cstring(&entry.d_name[0]))
		if name != "." && name != ".." {append(&list, strings.clone(name))}
	}
	return list[:], {} // safety: never deleted; the arena of the command owns it
}
