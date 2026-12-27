#+build freebsd, openbsd, netbsd
package main

import "core:sys/posix"

copy_attributes :: proc(source, destination: string, follow: bool) -> Text_Error {
	return {}
}

copy_file_flags :: proc(info: ^posix.stat_t, destination: string, follow: bool) -> Text_Error {
	return {}
}
