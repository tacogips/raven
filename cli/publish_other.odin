#+build freebsd, openbsd, netbsd
package main

import "core:sys/posix"

rename_exclusive_errno :: proc(source, destination: cstring) -> int {
	return int(posix_errno_value(.ENOTSUP))
}
