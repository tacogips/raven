package reuse

import "core:slice"
import "core:strings"
import "../formal"
import rule "rule"

Odin_Use :: struct {
	vendor, shared: bool,
	runtime: string,
	system: [dynamic]string, // lifetime: slice owned by caller, names by capture cache
}

// lifetime: digests stay with the caller until add_odin has returned.
trust_runtime_sources :: proc(c: ^Capture, digests: []rule.Digest) {
	c.trusted_runtime = digests
}

// lifetime: c owns the joined path and the caller of add_odin owns use.
@(private)
odin_operand :: proc(c: ^Capture, source, dir: string, ref: formal.Reference, collections: []formal.Path_Pair, use: ^Odin_Use) -> (path: string, local: bool) {
	if colon := strings.index_byte(ref.path, ':'); colon >= 0 {
		collection, relative := ref.path[:colon], ref.path[colon+1:]
		switch collection {
		case "core", "base":
			return "", false
		case "vendor":
			use.vendor = true
			return "", false
		case "shared":
			use.shared = true
			return "", false
		case "system":
			if ref.kind == .Foreign {return "", false}
		}
		for pair in collections {
			if pair.path == collection {return clean_join(c, pair.value, relative), true}
		}
		problem_at(c, source, cat(c, "unknown Odin collection ", collection))
		return "", false
	}
	if strings.has_prefix(ref.path, "/") {return ref.path, true}
	if ref.kind == .Import {return clean_join(c, dir, ref.path), true}
	return join(c, dir, ref.path), true
}

@(private)
Odin_Walk :: struct {
	collections: []formal.Path_Pair,
	use: ^Odin_Use, // lifetime: add_odin owns the result during the walk.
	program, dormant: bool,
	tests, live, rest: [dynamic]string, // lifetime: paths belong to the capture.
}

@(private)
odin_refs :: proc(c: ^Capture, operand: string) -> formal.Odin_References {
	// lifetime: the cache owns this entry until its next insertion.
	entry := &c.cache.entries[operand]
	if !entry.has_refs {
		refs, err := formal.odin_references(entry.text, c.cache.allocator)
		if err != nil {give_up(c, "out of memory"); return {}}
		entry.refs = refs
		entry.has_refs = true
	}
	return entry.refs
}

@(private)
odin_program :: proc(c: ^Capture, operand: string) -> formal.Program_File {
	// lifetime: the cache owns this entry until its next insertion.
	entry := &c.cache.entries[operand]
	if !entry.has_program {
		program, err := formal.scan_program(operand, entry.text, c.cache.allocator)
		if err != nil {give_up(c, "out of memory"); return {}}
		entry.program = program
		entry.has_program = true
	}
	return entry.program
}

@(private)
record_odin_file :: proc(c: ^Capture, files: ^[dynamic]string, path: string) {
	if _, err := append(files, path); err != nil {give_up(c, "out of memory")}
}

@(private)
odin_start :: proc(c: ^Capture, operand: string, info: formal.Program_File) -> string {
	switch info.start {
	case "": return ""
	case "attribute": return cat(c, operand, " uses @(", info.word, ")")
	case "global": return cat(c, operand, " uses a global initialiser for ", info.word)
	case "import": return cat(c, operand, " uses ", info.word)
	}
	return cat(c, operand, " uses ", info.start)
}

@(private)
odin_source :: proc(c: ^Capture, operand: string, item: Entry, walk: ^Odin_Walk, depth: int) {
	if c.failed {return}
	if depth > 128 {problem_at(c, operand, "Odin import nesting or symlink cycle"); return}
	if !visit(c, operand) {return}
	file_fact(c, operand, item)
	switch item.kind {
	case .Missing, .Unreadable:
	case .Directory:
		for name in item.names {
			if !strings.has_suffix(name, ".odin") {continue}
			path := join(c, operand, name)
			if walk.program && !walk.dormant && formal.is_test_file(path) {
				record_odin_file(c, &walk.tests, path)
				continue
			}
			next := entry_of(c, path, true)
			if next.kind != .Regular {problem_at(c, path, "expected an Odin source file"); return}
			odin_source(c, path, next, walk, depth+1)
		}
	case .Regular:
		if walk.program {
			if !walk.dormant {
				record_odin_file(c, &walk.live, operand)
			} else if !formal.is_test_file(operand) || !slice.contains(walk.tests[:], operand) {
				record_odin_file(c, &walk.rest, operand)
			}
		}
		if c.failed {return}
		if c.link {
			program_source_words(c, operand, item.text, &walk.use.system, true)
			if c.failed {return}
		}
		refs := odin_refs(c, operand)
		if c.failed {return}
		if refs.problem != "" {
			problem_at(c, operand, cat(c, "cannot resolve Odin ", refs.problem))
			return
		}
		if walk.program && walk.dormant && walk.use.runtime == "" {
			info := odin_program(c, operand)
			walk.use.runtime = odin_start(c, operand, info)
		} else if refs.runtime != "" && walk.use.runtime == "" {
			trusted := false
			for digest in c.trusted_runtime {
				if rule.same_digest(digest, item.digest) {trusted = true; break}
			}
			if !trusted {walk.use.runtime = cat(c, operand, " uses ", refs.runtime)}
		}
		dir := formal.path_dir(operand)
		for ref in refs.list {
			path, local := odin_operand(c, operand, dir, ref, walk.collections, walk.use)
			if c.failed {return}
			if !local {continue}
			switch ref.kind {
			case .Import:
				dependency := entry_of(c, path)
				if dependency.kind == .Regular {problem_at(c, path, "expected an Odin package"); return}
				odin_source(c, path, dependency, walk, depth+1)
			case .Foreign:
				foreign_input(c, path)
			case .Load:
				file_fact(c, path, entry_of(c, path))
			case .Load_Directory:
				for name in add_directory(c, path, false) {
					child := join(c, path, name)
					file_fact(c, child, entry_of(c, child))
				}
			}
		}
	}
}

@(private)
check_program_names :: proc(c: ^Capture, walk: ^Odin_Walk) {
	for files in ([2][]string{walk.tests[:], walk.rest[:]}) {
		for file in files {
			info := odin_program(c, file)
			if c.failed {return}
			if len(info.calls) == 0 {continue}
			dir := formal.path_dir(file)
			for others in ([3][]string{walk.tests[:], walk.live[:], walk.rest[:]}) {
				for other in others {
					if file == other || formal.path_dir(other) != dir {continue}
					other_info := odin_program(c, other)
					if c.failed {return}
					if variable := formal.redeclared_call(info, other_info); variable != "" {
						walk.use.runtime = cat(c, file, " uses a global initialiser for ", variable)
						return
					}
				}
			}
		}
	}
	for live in walk.live {
		info := odin_program(c, live)
		if c.failed {return}
		if info.second != "" {
			walk.use.runtime = cat(c, live, " ", info.second)
			if info.second_word != "" {
				walk.use.runtime = cat(c, walk.use.runtime, " ", info.second_word, " a second name")
			}
			return
		}
		dir := formal.path_dir(live)
		for test in walk.tests {
			test_info := odin_program(c, test)
			if c.failed {return}
			test_dir := formal.path_dir(test)
			name := ""
			if dir == test_dir {name = formal.names_test_file(info, test_info)}
			if name == "" {
				for selected in info.selected {
					if !slice.contains(test_info.names, selected.member) {continue}
					path, local := odin_operand(c, live, dir, {.Import, selected.path}, walk.collections, walk.use)
					if local {
						if path != test_dir {continue}
					} else if strings.has_prefix(selected.path, "core:") || strings.has_prefix(selected.path, "base:") {
						continue
					}
					name = formal.selects_test_file(info, test_info, selected.path)
					break
				}
			}
			if name != "" {
				walk.use.runtime = cat(c, test, " declares ", name, ", which ", live, " names")
				return
			}
		}
	}
}

add_odin :: proc(c: ^Capture, operand: string, collections: []formal.Path_Pair, ordinary_program := false) -> Odin_Use {
	use: Odin_Use
	if c.link {
		names, err := make([dynamic]string, c.allocator)
		if err != nil {give_up(c, "out of memory"); return {}}
		use.system = names
	}
	item := entry_of(c, operand, true)
	if item.kind == .Missing {problem_at(c, operand, "Odin source does not exist")}
	// lifetime: use stays in add_odin until both passes return.
	walk := Odin_Walk{collections = collections, use = &use, program = ordinary_program}
	defer delete(walk.tests)
	defer delete(walk.live)
	defer delete(walk.rest)
	if ordinary_program {
		walk.tests.allocator = c.allocator
		walk.live.allocator = c.allocator
		walk.rest.allocator = c.allocator
	}
	if ordinary_program && item.kind == .Regular && formal.is_test_file(operand) {
		record_odin_file(c, &walk.tests, operand)
	} else {
		odin_source(c, operand, item, &walk, 0)
	}
	if ordinary_program && !c.failed {
		walk.dormant = true
		for test in walk.tests {
			next := entry_of(c, test, true)
			if next.kind != .Regular {problem_at(c, test, "expected an Odin source file"); break}
			odin_source(c, test, next, &walk, 0)
		}
		if !c.failed && use.runtime == "" {check_program_names(c, &walk)}
	}
	return use
}

