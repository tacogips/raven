package main

// The lexical path rules of Python's pathlib on POSIX.

import "core:strings"

// str(PurePosixPath(text)): repeated separators and "." dropped, ".." and exactly two
// leading slashes kept.
py_path :: proc(input: string, windows := ODIN_OS == .Windows) -> string {
	text := native_path(input, windows)
	root := text[:path_root(text, windows)]
	parts := make([dynamic]string)
	for part in strings.split(text[len(root):], "/") {
		if part != "" && part != "." {append(&parts, part)}
	}
	joined := strings.join(parts[:], "/")
	result := strings.concatenate({root, joined})
	return result if result != "" else "."
}

// Path(a) / b
path_join :: proc(left, right: string, windows := ODIN_OS == .Windows) -> string {
	a := native_path(left, windows)
	b := native_path(right, windows)
	if a == "" || path_root(b, windows) != 0 {return py_path(b, windows)}
	sep := "" if strings.has_suffix(a, "/") else "/"
	return py_path(strings.concatenate({a, sep, b}), windows)
}

// Path.name of a normalized path.
path_name :: proc(p: string) -> string {
	if p == "." {return ""}
	return p[strings.last_index_byte(p, '/') + 1:]
}

// Path.parent of a normalized path.
path_parent :: proc(input: string, windows := ODIN_OS == .Windows) -> string {
	p := native_path(input, windows)
	if windows && path_root(p, windows) == 3 {
		return p[:max(3, strings.last_index_byte(p, '/'))]
	}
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

drive_prefix :: proc(p: string) -> bool {
	return len(p) >= 2 && p[1] == ':' && ((p[0] >= 'A' && p[0] <= 'Z') || (p[0] >= 'a' && p[0] <= 'z'))
}

native_path :: proc(input: string, windows := ODIN_OS == .Windows) -> string {
	if !windows {return input}
	text, _ := strings.replace_all(input, "\\", "/")
	if strings.has_prefix(text, "//?/") && path_root(text[4:], true) == 3 {
		return text[4:]
	}
	return text
}

path_root :: proc(p: string, windows := ODIN_OS == .Windows) -> int {
	if windows && drive_prefix(p) && len(p) >= 3 && p[2] == '/' {return 3}
	if !strings.has_prefix(p, "/") {return 0}
	if strings.has_prefix(p, "//") && !strings.has_prefix(p, "///") {return 2}
	return 1
}

path_is_absolute :: proc(p: string, windows := ODIN_OS == .Windows) -> bool {
	root := path_root(native_path(p, windows), windows)
	return root == 3 if windows else root > 0
}

// Both inputs have already passed through native_path.
path_start :: proc(text, base: string, windows := ODIN_OS == .Windows) -> (start, rest: string, ok: bool) {
	root := path_root(text, windows)
	if !windows {
		if root != 0 {return "/", text[root:], true}
		return base, text, true
	}
	if root == 3 {return text[:3], text[3:], true}
	if strings.has_prefix(text, "//") || drive_prefix(text) || path_root(base, windows) != 3 {
		return "", "", false
	}
	if root == 1 {return base[:3], text[1:], true}
	return base, text, true
}

path_step :: proc(path, name: string, windows := ODIN_OS == .Windows) -> string {
	switch name {
	case "", ".": return path
	case "..": return path_parent(path, windows)
	}
	return join_path(path, name)
}
