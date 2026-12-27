#+build linux
package main

import "core:strings"
import "core:sys/posix"

foreign import libc "system:c"

foreign libc {
	llistxattr :: proc(path: cstring, list: [^]byte, size: uint) -> int ---
	listxattr :: proc(path: cstring, list: [^]byte, size: uint) -> int ---
	getxattr :: proc(path, name: cstring, value: rawptr, size: uint) -> int ---
	lgetxattr :: proc(path, name: cstring, value: rawptr, size: uint) -> int ---
	setxattr :: proc(path, name: cstring, value: rawptr, size: uint, flags: i32) -> i32 ---
	lsetxattr :: proc(path, name: cstring, value: rawptr, size: uint, flags: i32) -> i32 ---
}

// shutil._copyxattr: unsupported attributes are skipped.
copy_attributes :: proc(source, destination: string, follow: bool) -> Text_Error {
	ignored :: proc(code: int) -> bool {
		#partial switch posix_errno(code) {
		case .ENOTSUP, .ENODATA, .EINVAL, .EACCES, .EPERM:
			return true
		}
		return false
	}
	from, to := cstr(source), cstr(destination)
	size := listxattr(from, nil, 0) if follow else llistxattr(from, nil, 0)
	if size <= 0 {
		if size < 0 && !ignored(last_errno()) {return os_error(last_errno(), source)}
		return {}
	}
	names := make([]byte, size)
	size = listxattr(from, raw_data(names), uint(size)) if follow else llistxattr(from, raw_data(names), uint(size))
	if size < 0 {return os_error(last_errno(), source)}
	for name in strings.split(string(names[:size]), "\x00") {
		if name == "" {continue}
		key := cstr(name)
		length := getxattr(from, key, nil, 0) if follow else lgetxattr(from, key, nil, 0)
		if length >= 0 {
			value := make([]byte, length)
			length = getxattr(from, key, raw_data(value), uint(length)) if follow else lgetxattr(from, key, raw_data(value), uint(length))
			if length >= 0 {
				result := setxattr(to, key, raw_data(value), uint(length), 0) if follow else lsetxattr(to, key, raw_data(value), uint(length), 0)
				if result == 0 {continue}
			}
		}
		if !ignored(last_errno()) {return os_error(last_errno(), destination)}
	}
	return {}
}

copy_file_flags :: proc(info: ^posix.stat_t, destination: string, follow: bool) -> Text_Error {
	return {}
}
