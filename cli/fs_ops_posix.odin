#+build !windows
package main

// The real system calls of Fs_Ops, the metadata copy of shutil.copy2 and the removal of
// a tree by descriptor.

import "core:strings"
import "core:sys/posix"

system_fs_ops :: proc() -> Fs_Ops {
	return Fs_Ops {
		rename_exclusive = proc(data: rawptr, source, destination: string) -> Text_Error {return rename_exclusive(source, destination)},
		symlink = proc(data: rawptr, target, path: string) -> Text_Error {return make_link(target, path)},
		mkdir = proc(data: rawptr, path: string) -> Text_Error {return make_dir(path)},
		rmdir = proc(data: rawptr, path: string) -> Text_Error {return remove_dir(path)},
		unlink = proc(data: rawptr, path: string) -> Text_Error {return remove_file(path)},
		list_dir = proc(data: rawptr, path: string) -> ([]string, Text_Error) {return list_directory(path)},
		copy_entry = proc(data: rawptr, source, destination: string) -> Text_Error {return copy_artifact(source, destination)},
		remove_tree = proc(data: rawptr, path: string) -> Text_Error {return remove_tree(path)},
		exists = proc(data: rawptr, path: string) -> (bool, Text_Error) {
			x: Attempt
			found, ok := path_exists(&x, path)
			return found && ok, x.err
		},
		pending_signal = proc(data: rawptr) -> bool {
			pending: posix.sigset_t
			if posix.sigpending(&pending) != .OK {return false}
			return posix.sigismember(&pending, .SIGINT) == 1 || posix.sigismember(&pending, .SIGTERM) == 1 || posix.sigismember(&pending, .SIGHUP) == 1
		},
	}
}

// Data, mode, times and flags, as shutil.copy2; a FIFO is recreated and never opened.
copy_artifact :: proc(source, destination: string) -> Text_Error {
	info: posix.stat_t
	if posix.lstat(cstr(source), &info) != .OK {return os_error(last_errno(), source)}
	if posix.S_ISFIFO(info.st_mode) {
		if posix.mkfifo(cstr(destination), info.st_mode - posix.S_IFMT) != .OK {return os_error(last_errno(), destination)}
		return copy_metadata(source, destination, true)
	}
	if !posix.S_ISREG(info.st_mode) {
		return Text_Error{kind = "ValueError", message = strings.concatenate({"cannot migrate active socket or device: ", source})}
	}
	input := posix.open(cstr(source), {.CLOEXEC})
	if input < 0 {return os_error(last_errno(), source)}
	defer posix.close(input)
	all := posix.mode_t{.IRUSR, .IWUSR, .IRGRP, .IWGRP, .IROTH, .IWOTH}
	output := posix.open(cstr(destination), {.WRONLY, .CREAT, .TRUNC, .CLOEXEC}, all)
	if output < 0 {return os_error(last_errno(), destination)}
	code := 0
	failed := destination
	chunk: [65536]byte
	for code == 0 {
		n := posix.read(input, &chunk[0], len(chunk))
		if n < 0 {
			if posix.errno() == .EINTR {continue}
			code, failed = last_errno(), source
			break
		}
		if n == 0 {break}
		code = write_all(output, string(chunk[:n]))
	}
	if posix.close(output) != .OK && code == 0 {code = last_errno()}
	if code != 0 {return os_error(code, failed)}
	return copy_metadata(source, destination, true)
}

// shutil.copystat. follow is false for the two ends of a symbolic link.
copy_metadata :: proc(source, destination: string, follow: bool) -> Text_Error {
	info: posix.stat_t
	read := posix.stat(cstr(source), &info) if follow else posix.lstat(cstr(source), &info)
	if read != .OK {return os_error(last_errno(), source)}
	times := [2]posix.timespec{info.st_atim, info.st_mtim}
	flags: posix.AT_Flags
	if !follow {flags = {.SYMLINK_NOFOLLOW}}
	if posix.utimensat(posix.AT_FDCWD, cstr(destination), &times, flags) != .OK {
		return os_error(last_errno(), destination)
	}
	if err := copy_attributes(source, destination, follow); err.kind != "" {return err}
	mode := info.st_mode - posix.S_IFMT
	if posix.fchmodat(posix.AT_FDCWD, cstr(destination), mode, flags) != .OK {
		unsupported := last_errno()
		if follow || unsupported != int(posix_errno_value(.ENOTSUP)) && unsupported != int(posix_errno_value(.EOPNOTSUPP)) {
			return os_error(unsupported, destination)
		}
	}
	return copy_file_flags(&info, destination, follow)
}

// shutil.rmtree: every entry is removed through its parent's descriptor; no link is
// followed. Errors name the full path.
remove_tree :: proc(path: string) -> Text_Error {
	info: posix.stat_t
	if posix.lstat(cstr(path), &info) != .OK {return os_error(last_errno(), path)}
	if posix.S_ISLNK(info.st_mode) {return Text_Error{kind = "OSError", message = "Cannot call rmtree on a symbolic link"}}
	directory := posix.open(cstr(path), {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
	if directory < 0 {return os_error(last_errno(), path)}
	if err := remove_contents(directory, path); err.kind != "" {return err}
	if posix.rmdir(cstr(path)) != .OK {return os_error(last_errno(), path)}
	return {}
}

// Empties the directory open at fd and closes it.
remove_contents :: proc(fd: posix.FD, path: string) -> Text_Error {
	dir := posix.fdopendir(fd)
	if dir == nil {
		code := last_errno()
		posix.close(fd)
		return os_error(code, path)
	}
	defer posix.closedir(dir)
	names, list_err := read_names(dir, path)
	if list_err.kind != "" {return list_err}
	for name in names {
		full := strings.concatenate({path, "/", name})
		leaf := cstr(name)
		info: posix.stat_t
		if posix.fstatat(fd, leaf, &info, {.SYMLINK_NOFOLLOW}) != .OK {return os_error(last_errno(), full)}
		if posix.S_ISDIR(info.st_mode) {
			child := posix.openat(fd, leaf, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
			if child < 0 {return os_error(last_errno(), full)}
			if err := remove_contents(child, full); err.kind != "" {return err}
			if posix.unlinkat(fd, leaf, {.REMOVEDIR}) != .OK {return os_error(last_errno(), full)}
		} else if posix.unlinkat(fd, leaf, {}) != .OK {
			return os_error(last_errno(), full)
		}
	}
	return {}
}
