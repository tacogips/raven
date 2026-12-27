package main

// A child whose output is captured, with the exit status the Python helpers saw:
// the exit code, or -N when signal N ended it.

import "core:os"
import "core:strings"

Captured :: struct {
	status:         int,
	stdout, stderr: []byte,
}

// The program as execvp would find it on the given PATH. errno is ENOENT or EACCES
// when there is none.
resolve_program :: proc(name, path_value: string) -> (path: string, errno: int) {
	if has_path_separator(name) {
		if os.exists(name) && !is_executable_file(name) {return "", errno_value_denied()}
		return name, 0
	}
	denied := false
	for dir in strings.split(path_value, ":") {
		candidate := join_path(dir if dir != "" else ".", name)
		if is_executable_file(candidate) {return candidate, 0}
		if os.exists(candidate) {denied = true}
	}
	return "", errno_value_denied() if denied else errno_value_missing()
}
