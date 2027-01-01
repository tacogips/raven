package main

// The files of a project as `raven verify` sees them (design 3.1): what git tracks and what it
// does not ignore, or the directory tree without git. Everything lives in the command arena.

import "core:os"
import "core:slice"
import "core:strings"
import "../formal"
import q "../quint-odin"

SUPPORT_MARK :: "quint-odin/.raven-support"

Outside :: struct {
	dots: bool,
	list:    [dynamic]formal.Finding,
	dot_top: map[string]bool, // top dot directories that hold formal files
}

// git, when a .git is in the working directory or an ancestor.
has_git_directory :: proc() -> bool {
	dir, err := os.get_working_directory(context.allocator)
	if err != nil {return false}
	for {
		if path_lexists(join_path(dir, ".git")) {return true}
		parent := dirname(dir)
		if parent == dir {return false}
		dir = parent
	}
}

formal_name :: proc(path: string) -> bool {
	return strings.has_suffix(path, ".qnt") || strings.has_suffix(path, ".lean") ||
		strings.has_suffix(path, ".itf.json") || basename(path) == "raven.model.json"
}

// The first component that starts with a dot, ".git" and ".raven" being of no interest.
dot_directory :: proc(path: string) -> (top: string, inside: bool) {
	end := 0
	rest := path
	for {
		i := strings.index_byte(rest, '/')
		if i < 0 {return "", false}
		name := rest[:i]
		end += i
		if strings.has_prefix(name, ".") {return path[:end], true}
		end += 1
		rest = rest[i + 1:]
	}
}

apalache_path :: proc(path: string) -> bool {
	return path == "_apalache-out" || strings.has_prefix(path, "_apalache-out/") || strings.contains(path, "/_apalache-out/")
}

// Adds a regular file of the project to the candidates, or the reason it is none.
candidate :: proc(path: string, files: ^[dynamic]string, outside: ^Outside) -> int {
	if apalache_path(path) {return 0}
	if outside.dots {
		rest := path
		for component in strings.split_iterator(&rest, "/") {
			if component == ".git" || component == ".raven" {return 0}
		}
	}
	if top, dot := dot_directory(path); dot {
		if top == ".git" || top == ".raven" || strings.has_suffix(top, "/.raven") || strings.has_suffix(top, "/.git") {return 0}
		if !outside.dots {
			if formal_name(path) {outside.dot_top[top] = true}
			return 0
		}
	}
	if !outside.dots && strings.has_prefix(basename(path), ".") {return 0}
	info, errno := stat_entry(path, true)
	if errno != 0 {
		if is_missing_errno(errno) {return 0}
		when ODIN_OS != .Windows {
			if errno == errno_not_directory() {return 0}
		}
		return fail(EXIT_FAILURE, "cannot inspect %s: %s", path, os_error(errno, path).message)
	}
	if info.kind != .Regular {return 0} // a linked directory or special
	append(files, path)
	return 0
}

nested_checkout :: proc(outside: ^Outside, path: string) {
	append(&outside.list, formal.Finding{path = path, reason = "another checkout; run raven verify there"})
}

git_files :: proc(files: ^[dynamic]string, outside: ^Outside) -> int {
	for argv in ([][]string{{"git", "ls-files", "-z", "-s"}, {"git", "ls-files", "-z", "-o", "--exclude-standard"}}) {
		out, code := run_capture(argv)
		if code != 0 {
			return fail(EXIT_FAILURE, "%s failed (status %d); the files of the project are unknown", strings.join(argv, " "), code)
		}
		staged := argv[len(argv) - 1] == "-s"
		rest := out
		for {
			entry, more := strings.split_iterator(&rest, "\x00")
			if !more {break}
			if entry == "" {continue}
			path := entry
			if staged {
				tab := strings.index_byte(entry, '\t')
				if tab < 0 {continue}
				path = entry[tab + 1:]
				if strings.has_prefix(entry, "160000 ") {
					nested_checkout(outside, path)
					continue
				}
			}
			if strings.has_suffix(path, "/") {
				nested_checkout(outside, strings.trim_suffix(path, "/"))
				continue
			}
			if code = candidate(path, files, outside); code != 0 {return code}
		}
	}
	return 0
}

walk_project :: proc(dir: string, files: ^[dynamic]string, outside: ^Outside) -> int {
	infos, err := os.read_directory_by_path(dir if dir != "" else ".", -1, context.allocator)
	if err != nil {return fail(EXIT_FAILURE, "cannot read %s: %v", dir if dir != "" else ".", err)}
	for info in infos {
		rel := join_path(dir, info.name)
		if info.type == .Directory {
			if info.name == ".git" || info.name == ".raven" || info.name == "_apalache-out" {continue}
			if (outside.dots || !strings.has_prefix(info.name, ".")) && path_lexists(join_path(rel, ".git")) {
				nested_checkout(outside, rel)
				continue
			}
			if code := walk_project(rel, files, outside); code != 0 {return code}
			continue
		}
		if code := candidate(rel, files, outside); code != 0 {return code}
	}
	return 0
}

// #meta.source of an ITF trace, "" when the file is not JSON or names none.
trace_source :: proc(data: []byte) -> string {
	value, err := q.json_parse(data, context.allocator)
	if err != nil {return ""}
	root, ok := value.(q.Json_Object)
	if !ok {return ""}
	for member in root {
		if member.key != "#meta" {continue}
		meta, is_object := member.value.(q.Json_Object)
		if !is_object {return ""}
		for item in meta {
			if item.key == "source" {
				text, _ := item.value.(string)
				return strings.trim_prefix(text, "./")
			}
		}
	}
	return ""
}

lean_imports :: proc(text: string) -> []string {
	out := make([dynamic]string)
	rest := text
	for {
		line, more := strings.split_lines_iterator(&rest)
		if !more {break}
		if module, ok := parse_import(line); ok {append(&out, module)}
	}
	return out[:]
}

// One candidate as a source; ok is false when it is nothing raven reads.
read_source :: proc(path: string) -> (source: formal.Source, ok: bool, code: int) {
	source.path = path
	name := basename(path)
	switch {
	case name == "raven.model.json":
		source.kind = .Manifest
	case strings.has_suffix(path, ".itf.json"):
		source.kind = .Trace
	case strings.has_suffix(path, ".qnt"):
		source.kind = .Quint
	case strings.has_suffix(path, ".lean"):
		source.kind = .Lean
	case strings.has_suffix(path, ".odin"):
		source.kind = .Odin
	case:
		return source, false, 0
	}
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		return source, false, fail(EXIT_FAILURE, "cannot read %s: %v", path, read_err)
	}
	switch source.kind {
	case .Manifest:
		m, _, failure := read_manifest(path, data)
		if failure.kind == "" {
			source.model = normalize_path(m.spec) if m.spec != "" else ""
			source.prefix = m.prefix
		}
	case .Trace:
		source.model = trace_source(data)
	case .Quint, .Odin:
		source.text = string(data)
	case .Lean:
		source.text = string(data)
		source.imports = lean_imports(source.text)
	case .Support:
	}
	return source, true, 0
}

// Match a Quint file to the inventory without folding names on case-sensitive volumes.
Quint_Identities :: map[[2]u64][dynamic]int

quint_matches :: proc(names: Quint_Identities, path: string) -> []int {
	if path == "" || strings.contains(path, "\x00") {return nil}
	info, err := stat_entry(path, true)
	if err != 0 || info.inode == 0 {return nil}
	return names[[2]u64{info.dev, info.inode}][:]
}

quint_inputs :: proc(sources: []formal.Source, names: Quint_Identities, spec: string, imports: []string, paths: ^[dynamic]string) {
	for name in imports {
		// Quint joins the string to the importing file's directory, even when
		// it begins with a slash. It normalizes before opening the file.
		path := normalize_path(join_path(dirname(spec), strings.concatenate({name, ".qnt"})))
		for at in quint_matches(names, path) {append(paths, sources[at].path)}
	}
}

resolve_quint_inputs :: proc(sources: []formal.Source) -> int {
	names := make(Quint_Identities)
	imports := make([][]string, len(sources))
	for source, i in sources {
		if source.kind != .Quint {continue}
		info, err := stat_entry(source.path, true)
		if err != 0 || info.inode == 0 {continue}
		key := [2]u64{info.dev, info.inode}
		indexes := names[key]
		append(&indexes, i)
		names[key] = indexes
	}
	for &source, i in sources {
		if source.kind != .Quint {continue}
		scanned, err := formal.quint_source_imports(source.text, context.allocator)
		if err != nil {return fail(EXIT_FAILURE, "cannot scan imports of %s: %v", source.path, err)}
		imports[i] = scanned
		paths: [dynamic]string
		quint_inputs(sources, names, source.path, scanned, &paths)
		source.quint_inputs = paths[:]
	}
	for &source in sources {
		if source.kind != .Manifest {continue}
		matches := quint_matches(names, source.model)
		if len(matches) == 0 {continue}
		paths: [dynamic]string
		for at in matches {append(&paths, sources[at].path)}
		quint_inputs(sources, names, source.model, imports[matches[0]], &paths)
		source.quint_inputs = paths[:]
	}
	return 0
}

// The sources of the project in the working directory and what is not searched.
project_sources :: proc() -> (sources: []formal.Source, outside: []formal.Finding, code: int) {
	files := make([dynamic]string)
	found := Outside{list = make([dynamic]formal.Finding), dot_top = make(map[string]bool)}
	if has_git_directory() {
		if code = git_files(&files, &found); code != 0 {return}
	} else {
		if code = walk_project("", &files, &found); code != 0 {return}
	}
	slice.sort(files[:])
	out := make([dynamic]formal.Source)
	for path, i in files {
		if i > 0 && files[i - 1] == path {continue}
		source, ok, read_code := read_source(path)
		if read_code != 0 {return nil, nil, read_code}
		if ok {append(&out, source)}
	}
	if code = resolve_quint_inputs(out[:]); code != 0 {return}
	if os.is_file(SUPPORT_MARK) {append(&out, formal.Source{path = SUPPORT_MARK, kind = .Support})}
	tops := make([dynamic]string)
	for top in found.dot_top {append(&tops, top)}
	slice.sort(tops[:])
	for top in tops {
		append(&found.list, formal.Finding{path = top, reason = "skipped: formal files in a dot directory"})
	}
	// safety: the result lives in the caller's arena or the command arena and is never deleted alone
	return out[:], found.list[:], 0
}
