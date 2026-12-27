package main

// Private directories named as Python's tempfile names them.

import "core:math/rand"
import "core:os"
import "core:strings"

random_suffix :: proc() -> string {
	alphabet := "abcdefghijklmnopqrstuvwxyz0123456789_"
	b := strings.builder_make()
	for _ in 0 ..< 8 {strings.write_byte(&b, alphabet[rand.int_max(len(alphabet))])}
	return strings.to_string(b)
}

// Python's os.makedirs(path, exist_ok=True).
make_directories :: proc(path: string) -> Text_Error {
	if os.is_directory(path) {return {}}
	if parent := dirname(path); parent != "." && parent != path && !os.exists(parent) {
		if err := make_directories(parent); err.kind != "" {return err}
	}
	if err := os.make_directory(path); err != nil {
		if os.is_directory(path) {return {}}
		return os_error(errno_of(err), path)
	}
	return {}
}

// Python's tempfile.mkdtemp(prefix=prefix, dir=parent); the result is parent/name.
make_scratch :: proc(parent, prefix: string) -> (path: string, err: Text_Error) {
	for _ in 0 ..< 1000 {
		path = strings.concatenate({parent, "/", prefix, random_suffix()})
		make_error := os.make_directory(path, {.Read_User, .Write_User, .Execute_User})
		if make_error == nil {return path, {}}
		if !os.exists(path) {return "", os_error(errno_of(make_error), path)}
	}
	return "", Text_Error{kind = "FileExistsError", message = "no usable temporary directory name found"}
}
