#+build windows
package main

import "core:os"
import "core:strings"

stat_entry :: proc(path: string, follow: bool) -> (info: Entry_Stat, errno: int) {
	result: os.File_Info
	err: os.Error
	if follow {
		result, err = os.stat(path, context.allocator)
	} else {
		result, err = os.lstat(path, context.allocator)
	}
	if err != nil {
		code := errno_of(err)
		return {}, code if code != 0 else 2
	}
	#partial switch result.type {
	case .Directory:
		info.kind = .Directory
	case .Regular:
		info.kind = .Regular
	case .Symlink:
		info.kind = .Symlink
	case:
		info.kind = .Other
	}
	info.inode = u64(result.inode)
	info.dev = u64(result.device)
	return info, 0
}

is_ignored_errno :: proc(errno: int) -> bool {return errno == 2 || errno == 3}
is_missing_errno :: proc(errno: int) -> bool {return errno == 2 || errno == 3}
is_exists_errno :: proc(errno: int) -> bool {return errno == 80 || errno == 183}
errno_not_directory :: proc() -> int {return 267}
errno_cross_device :: proc() -> int {return 17}

read_link :: proc(path: string) -> (target: string, errno: int) {
	result, err := os.read_link(path, context.allocator)
	if err != nil {return "", errno_of(err)}
	return result, 0
}

current_directory :: proc(x: ^Attempt) -> (path: string, ok: bool) {
	cwd, err := os.get_working_directory(context.allocator)
	if err != nil {return "", raise(x, os_error(errno_of(err), "."))}
	return cwd, true
}

home_directory :: proc() -> (string, bool) {
	value := os.get_env_alloc("USERPROFILE", context.allocator)
	return value, value != ""
}

user_directory :: proc(name: string) -> (string, bool) {return "", false}

make_dir :: proc(path: string) -> Text_Error {
	if err := os.make_directory(path); err != nil {return os_error(errno_of(err), path)}
	return {}
}

make_link :: proc(target, path: string) -> Text_Error {
	if err := os.symlink(target, path); err != nil {return os_error(errno_of(err), target, path)}
	return {}
}

remove_dir :: proc(path: string) -> Text_Error {
	if err := os.remove(path); err != nil {return os_error(errno_of(err), path)}
	return {}
}

remove_file :: proc(path: string) -> Text_Error {
	return remove_dir(path)
}

list_directory :: proc(path: string) -> (names: []string, err: Text_Error) {
	infos, read_error := os.read_directory_by_path(path, -1, context.allocator)
	if read_error != nil {return nil, os_error(errno_of(read_error), path)}
	list := make([dynamic]string)
	for info in infos {append(&list, strings.clone(info.name))}
	return list[:], {} // safety: never deleted; the arena of the command owns it
}
