#+build !windows
package main

import "core:sys/posix"

posix_errno :: proc(value: int) -> posix.Errno {
	return posix.Errno(value)
}

posix_errno_value :: proc(value: posix.Errno) -> i32 {
	return i32(value)
}

errno_text :: proc(errno: int) -> string {
	return string(posix.strerror(posix.Errno(errno)))
}

last_errno :: proc() -> int {
	return int(posix.errno())
}
