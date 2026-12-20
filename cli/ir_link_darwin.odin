package main

import "core:strings"
import "core:sys/posix"

ir_link_is_regular :: proc(path: string) -> bool {
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	info: posix.stat_t
	return posix.stat(cpath, &info) == .OK && posix.S_ISREG(info.st_mode)
}
