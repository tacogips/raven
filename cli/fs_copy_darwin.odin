#+build darwin
package main

import "core:sys/posix"

foreign import libc "system:System"

foreign libc {
	chflags :: proc(path: cstring, flags: u32) -> i32 ---
	lchflags :: proc(path: cstring, flags: u32) -> i32 ---
}

// macOS copy2 copies no extended attributes.
copy_attributes :: proc(source, destination: string, follow: bool) -> Text_Error {
	return {}
}

copy_file_flags :: proc(info: ^posix.stat_t, destination: string, follow: bool) -> Text_Error {
	result := chflags(cstr(destination), info.st_flags) if follow else lchflags(cstr(destination), info.st_flags)
	if result != 0 {
		code := last_errno()
		if code != int(posix_errno_value(.ENOTSUP)) && code != int(posix_errno_value(.EOPNOTSUPP)) {
			return os_error(code, destination)
		}
	}
	return {}
}
