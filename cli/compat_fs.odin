package main

// File predicates and resolution with the error behaviour of Python 3.13's pathlib.
// The first failure of a sequence is kept in the Attempt; a procedure then returns
// ok = false, so callers propagate it with or_return as Python propagates an exception.

import "core:strings"

Attempt :: struct {
	err: Text_Error,
}

raise :: proc(x: ^Attempt, err: Text_Error) -> bool {
	if x.err.kind == "" {x.err = err}
	return false
}

raise_value :: proc(x: ^Attempt, parts: ..string) -> bool {
	return raise(x, Text_Error{kind = "ValueError", message = strings.concatenate(parts)})
}

Entry_Kind :: enum {
	Missing,
	Directory,
	Regular,
	Symlink,
	Fifo,
	Other,
}

Entry_Stat :: struct {
	kind:       Entry_Kind,
	mode:       u32,
	dev, inode: u64,
}

// lstat or stat that reports a missing entry as such. Every other error is raised.
entry_stat :: proc(x: ^Attempt, path: string, follow: bool) -> (info: Entry_Stat, ok: bool) {
	info_, errno := stat_entry(path, follow)
	if errno != 0 && !is_ignored_errno(errno) {return {}, raise(x, os_error(errno, path))}
	return info_, true
}

path_exists :: proc(x: ^Attempt, path: string) -> (exists: bool, ok: bool) {
	info := entry_stat(x, path, true) or_return
	return info.kind != .Missing, true
}

path_is_dir :: proc(x: ^Attempt, path: string) -> (result: bool, ok: bool) {
	info := entry_stat(x, path, true) or_return
	return info.kind == .Directory, true
}

path_is_file :: proc(x: ^Attempt, path: string) -> (result: bool, ok: bool) {
	info := entry_stat(x, path, true) or_return
	return info.kind == .Regular, true
}

path_is_symlink :: proc(x: ^Attempt, path: string) -> (result: bool, ok: bool) {
	info := entry_stat(x, path, false) or_return
	return info.kind == .Symlink, true
}

// os.path.lexists: any error means no.
path_lexists :: proc(path: string) -> bool {
	_, errno := stat_entry(path, false)
	return errno == 0
}

// lstat where only a missing entry is expected: found = false for FileNotFoundError.
entry_mode :: proc(x: ^Attempt, path: string) -> (info: Entry_Stat, found, ok: bool) {
	result, errno := stat_entry(path, false)
	if errno == 0 {return result, true, true}
	if is_missing_errno(errno) {return {}, false, true}
	return {}, false, raise(x, os_error(errno, path))
}

same_file :: proc(x: ^Attempt, a, b: string) -> (result: bool, ok: bool) {
	first, first_errno := stat_entry(a, true)
	if first_errno != 0 {return false, raise(x, os_error(first_errno, a))}
	second, second_errno := stat_entry(b, true)
	if second_errno != 0 {return false, raise(x, os_error(second_errno, b))}
	if same, known := same_identity(first, second); known {return same, true}
	first_path := realpath(x, a, true) or_return
	second_path := realpath(x, b, true) or_return
	return first_path == second_path, true
}

same_identity :: proc(first, second: Entry_Stat) -> (same, known: bool) {
	if first.inode == 0 || second.inode == 0 {return false, false}
	return first.dev == second.dev && first.inode == second.inode, true
}

Realpath_Part :: struct {
	text:   string,
	marker: bool, // the target of the link below has been resolved
}

// Python's os.path.realpath. It keeps the spelling the caller gave, which the platform
// call does not on a case-insensitive volume.
realpath :: proc(x: ^Attempt, filename: string, strict: bool, windows := ODIN_OS == .Windows) -> (result: string, ok: bool) {
	if strings.index_byte(filename, 0) >= 0 {
		return "", raise_value(x, "lstat: embedded null character in path")
	}
	rest := make([dynamic]Realpath_Part)
	push :: proc(rest: ^[dynamic]Realpath_Part, text: string) -> int {
		parts := strings.split(text, "/")
		for i := len(parts) - 1; i >= 0; i -= 1 {append(rest, Realpath_Part{text = parts[i]})}
		return len(parts)
	}
	text := native_path(filename, windows)
	base := ""
	if !path_is_absolute(text, windows) && !(windows && (drive_prefix(text) || strings.has_prefix(text, "//"))) {
		base = current_directory(x) or_return
		base = native_path(base, windows)
	}
	path, tail, valid := path_start(text, base, windows)
	if !valid {return "", unsupported_path(x, filename)}
	part_count := push(&rest, tail)
	// A link being resolved maps to "" until its target is known.
	seen := make(map[string]string)
	for part_count > 0 {
		name := pop(&rest)
		if name.marker {
			link := pop(&rest)
			seen[link.text] = path
			continue
		}
		part_count -= 1
		if name.text == "" || name.text == "." {continue}
		if name.text == ".." {
			path = path_step(path, name.text, windows)
			continue
		}
		newpath := path_step(path, name.text, windows)
		info, errno := stat_entry(newpath, false)
		if errno != 0 {
			if strict {return "", raise(x, os_error(errno, newpath))}
			path = newpath
			continue
		}
		if info.kind != .Symlink {
			if strict && part_count > 0 && info.kind != .Directory {
				return "", raise(x, os_error(errno_not_directory(), newpath))
			}
			path = newpath
			continue
		}
		if resolved, found := seen[newpath]; found {
			if resolved != "" {
				path = resolved
				continue
			}
			// The link is not resolved yet, so it is part of a loop.
			if strict {
				_, loop_errno := stat_entry(newpath, true)
				if loop_errno != 0 {return "", raise(x, os_error(loop_errno, newpath))}
			}
			path = newpath
			continue
		}
		target, link_errno := read_link(newpath)
		if link_errno != 0 {
			if strict {return "", raise(x, os_error(link_errno, newpath))}
			path = newpath
			continue
		}
		start, remaining, target_valid := path_start(native_path(target, windows), path, windows)
		if !target_valid {return "", unsupported_path(x, target)}
		path = start
		seen[newpath] = ""
		append(&rest, Realpath_Part{text = newpath})
		append(&rest, Realpath_Part{marker = true})
		part_count += push(&rest, remaining)
	}
	return path, true
}

unsupported_path :: proc(x: ^Attempt, text: string) -> bool {
	return raise_value(x, "network and drive-relative paths are not supported: ", text)
}

// Path.resolve
resolve_path :: proc(x: ^Attempt, path: string, strict: bool) -> (result: string, ok: bool) {
	resolved := realpath(x, path, strict) or_return
	return py_path(resolved), true
}

// os.path.expanduser
expand_user_text :: proc(path: string) -> (result: string, known: bool) {
	if !strings.has_prefix(path, "~") {return path, true}
	end := strings.index_byte(path, '/')
	if end < 0 {end = len(path)}
	home: string
	found: bool
	if end == 1 {
		home, found = home_directory()
	} else {
		home, found = user_directory(path[1:end])
	}
	if !found {return path, false}
	home = strings.trim_right(home, "/")
	joined := strings.concatenate({home, path[end:]})
	return joined if joined != "" else "/", true
}

// Path.expanduser of a normalized path.
expand_user :: proc(x: ^Attempt, path: string) -> (result: string, ok: bool) {
	if !strings.has_prefix(path, "~") {return path, true}
	end := strings.index_byte(path, '/')
	first := path if end < 0 else path[:end]
	home, _ := expand_user_text(first)
	if strings.has_prefix(home, "~") {
		return "", raise(x, Text_Error{kind = "RuntimeError", message = "Could not determine home directory."})
	}
	return py_path(home if end < 0 else strings.concatenate({home, path[end:]})), true
}
