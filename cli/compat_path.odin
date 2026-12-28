package main

// The lexical path rules of Python's pathlib on POSIX.

import "core:strings"

// str(PurePosixPath(text)): repeated separators and "." dropped, ".." and exactly two
// leading slashes kept.
py_path :: proc(text: string) -> string {
	root := ""
	if strings.has_prefix(text, "/") {
		root = "//" if strings.has_prefix(text, "//") && !strings.has_prefix(text, "///") else "/"
	}
	parts := make([dynamic]string)
	for part in strings.split(text, "/") {
		if part != "" && part != "." {append(&parts, part)}
	}
	joined := strings.join(parts[:], "/")
	result := strings.concatenate({root, joined})
	return result if result != "" else "."
}

// Path(a) / b
path_join :: proc(a, b: string) -> string {
	if a == "" || strings.has_prefix(b, "/") {return py_path(b)}
	sep := "" if strings.has_suffix(a, "/") else "/"
	return py_path(strings.concatenate({a, sep, b}))
}

// Path.name of a normalized path.
path_name :: proc(p: string) -> string {
	if p == "." {return ""}
	return p[strings.last_index_byte(p, '/') + 1:]
}

// Path.parent of a normalized path.
path_parent :: proc(p: string) -> string {
	slash := strings.last_index_byte(p, '/')
	if slash < 0 {return "."}
	if strings.trim_left(p, "/") == "" {return p}
	head := p[:slash]
	if strings.trim_left(head, "/") == "" {return p[:slash + 1]}
	return head
}

// Path.is_relative_to: other is p or one of its parents. Both normalized.
path_is_relative_to :: proc(p, other: string) -> bool {
	current := p
	for {
		if current == other {return true}
		parent := path_parent(current)
		if parent == current {return false}
		current = parent
	}
}

path_is_absolute :: proc(p: string) -> bool {
	return strings.has_prefix(p, "/")
}
