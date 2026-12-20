package main

import "core:strings"
import "core:sys/posix"

make_test_fifo :: proc(path: string) -> bool {
	p := strings.clone_to_cstring(path)
	defer delete(p)
	return posix.mkfifo(p, {.IRUSR, .IWUSR}) == .OK
}
