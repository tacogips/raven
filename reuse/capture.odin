package reuse

import "core:crypto/sha2"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "../formal"
import rule "rule"

@(private)
File_Kind :: enum {Unreadable, Missing, Regular, Directory}

@(private)
Entry :: struct {
	kind: File_Kind,
	digest, witness: rule.Digest,
	// lifetime: the cache allocator owns source bytes and directory names.
	text: string,
	names: []string,
	has_text, linked: bool,
	refs: formal.Odin_References,
	program: formal.Program_File,
	has_refs, has_program: bool,
}

Cache :: struct {
	// lifetime: allocator owns all entries, paths and retained source text.
	entries: map[string]Entry,
	// lifetime: previous round's allocator must outlive this round.
	previous: ^Cache,
	allocator: mem.Allocator,
	project_root: string, // lifetime: borrowed from the caller for this round
}

@(private)
Fact :: struct {
	tag, value, group: string,
	witness: rule.Digest,
}

Capture :: struct {
	// lifetime: the caller owns the cache until the capture ends.
	cache: ^Cache,
	allocator: mem.Allocator,
	reason, local: string,
	lean_toolchain: bool,
	failed: bool,
	facts: [dynamic]Fact,
	group: string, // lifetime: add_tree owns this while walking the tree.
	seen: map[string]bool,
	trusted_runtime: []rule.Digest,
	covered: map[string]bool, // lifetime: cache of resolved file facts, owned by the capture.
	link: bool,
	lean_effect, lean_effect_file: string,
	lean_runs, lean_runs_file: string,
}

cache_make :: proc(allocator: mem.Allocator) -> (out: Cache, err: mem.Allocator_Error) {
	entries := make(map[string]Entry, 16, allocator) or_return
	return Cache{entries = entries, allocator = allocator}, nil
}

// The cache owns the captured entry, which is never refreshed by this lookup.
captured_digest :: proc(cache: ^Cache, path: string) -> (rule.Digest, bool) {
	entry, found := cache.entries[path]
	return entry.digest, found && entry.kind == .Regular
}

capture_make :: proc(cache: ^Cache, allocator: mem.Allocator) -> (out: Capture, err: mem.Allocator_Error) {
	facts := make([dynamic]Fact, allocator) or_return
	seen, seen_err := make(map[string]bool, 16, allocator)
	if seen_err != nil {
		delete(facts)
		return {}, seen_err
	}
	return Capture{cache = cache, allocator = allocator, facts = facts, seen = seen}, nil
}

capture_destroy :: proc(c: ^Capture) {
	for fact in c.facts {
		delete(fact.tag, c.allocator)
		delete(fact.value, c.allocator)
		delete(fact.group, c.allocator)
	}
	delete(c.facts)
	delete(c.seen)
	for path in c.covered {delete(path, c.allocator)}
	delete(c.covered)
	c^ = {}
}

give_up :: proc(c: ^Capture, reason: string) {
	if !c.failed {
		c.failed = true
		c.reason = reason
	}
}

@(private)
put_fact :: proc(c: ^Capture, tag, value: string, witness: rule.Digest = {}) {
	if c.failed {return}
	t, te := strings.clone(tag, c.allocator)
	if te != nil {give_up(c, "out of memory"); return}
	v, ve := strings.clone(value, c.allocator)
	if ve != nil {
		delete(t, c.allocator)
		give_up(c, "out of memory")
		return
	}
	group, group_err := strings.clone(c.group, c.allocator)
	if group_err != nil {
		delete(t, c.allocator)
		delete(v, c.allocator)
		give_up(c, "out of memory")
		return
	}
	if _, err := append(&c.facts, Fact{t, v, group, witness}); err != nil {
		delete(group, c.allocator)
		delete(t, c.allocator)
		delete(v, c.allocator)
		give_up(c, "out of memory")
	}
}

add_value :: proc(c: ^Capture, tag, value: string) {
	put_fact(c, tag, value)
}

add_digest :: proc(c: ^Capture, tag: string, digest: rule.Digest, witness: rule.Digest = {}) {
	bytes := digest_bytes(digest)
	put_fact(c, tag, string(bytes[:]), witness)
}

@(private)
digest_bytes :: proc(d: rule.Digest) -> [32]byte {
	words := [4]u64be{u64be(d.a), u64be(d.b), u64be(d.c), u64be(d.d)}
	return transmute([32]byte)words
}

@(private)
bytes_digest :: proc(bytes: [32]byte) -> rule.Digest {
	words := transmute([4]u64be)bytes
	return {u64(words[0]), u64(words[1]), u64(words[2]), u64(words[3])}
}

@(private)
finish_hash :: proc(h: ^sha2.Context_256) -> rule.Digest {
	bytes: [32]byte
	sha2.final(h, bytes[:])
	return bytes_digest(bytes)
}

content_digest :: proc(text: string) -> rule.Digest {
	h: sha2.Context_256
	sha2.init_256(&h)
	sha2.update(&h, transmute([]byte)text)
	return finish_hash(&h)
}

@(private)
encode_fact :: proc(h: ^sha2.Context_256, tag, value: string) {
	size: [32]byte
	n, _ := strconv.write_int(size[:], i64(len(value)), 10)
	sha2.update(h, transmute([]byte)tag)
	sha2.update(h, {0})
	sha2.update(h, transmute([]byte)n)
	sha2.update(h, {0})
	sha2.update(h, transmute([]byte)value)
}

capture_end :: proc(c: ^Capture) -> rule.Inputs {
	if c.failed {return {}}
	slice.sort_by(c.facts[:], proc(a, b: Fact) -> bool {
		if a.tag != b.tag {return a.tag < b.tag}
		if a.value != b.value {return a.value < b.value}
		if a.witness.a != b.witness.a {return a.witness.a < b.witness.a}
		if a.witness.b != b.witness.b {return a.witness.b < b.witness.b}
		if a.witness.c != b.witness.c {return a.witness.c < b.witness.c}
		return a.witness.d < b.witness.d
	})
	h, w: sha2.Context_256
	sha2.init_256(&h)
	sha2.init_256(&w)
	encode_fact(&h, "format", "1")
	for fact in c.facts {
		encode_fact(&h, fact.tag, fact.value)
		bytes := digest_bytes(fact.witness)
		sha2.update(&w, bytes[:])
	}
	return rule.Inputs{true, finish_hash(&h), finish_hash(&w)}
}

@(private)
problem_at :: proc(c: ^Capture, path, problem: string) {
	if c.failed {return}
	give_up(c, cat(c, path, ": ", problem))
}

@(private)
cat :: proc(c: ^Capture, parts: ..string) -> string {
	value, err := strings.concatenate(parts, c.allocator)
	if err != nil {give_up(c, "out of memory")}
	return value
}

@(private)
join :: proc(c: ^Capture, dir, name: string) -> string {
	if c.failed {return ""}
	// Keep the lexical spelling through symlinks for Odin's relative operands.
	path, err := strings.concatenate({dir, "/", name}, c.allocator)
	if err != nil {give_up(c, "out of memory")}
	return path
}

@(private)
entry_of :: proc(c: ^Capture, path: string, text: bool = false, tool: bool = false) -> Entry {
	if c.failed {return {}}
	if path == "" || strings.contains_any(path, "\x00\r\n") {
		give_up(c, "input path contains an invalid byte")
		return {}
	}
	if item, found := c.cache.entries[path]; found && (!text || item.kind != .Regular || item.has_text) {
		return item
	}
	previous: Entry
	if tool && c.cache.previous != nil {previous = c.cache.previous.entries[path]}
	item := capture_entry(path, text, previous, c.cache.project_root, c.cache.allocator)
	if item.kind == .Unreadable {
		problem_at(c, path, "cannot read input")
		return item
	}
	key, err := strings.clone(path, c.cache.allocator)
	if err != nil {give_up(c, "out of memory"); return {}}
	if _, set_err := map_insert(&c.cache.entries, key, item); set_err != nil {
		delete(key, c.cache.allocator)
		give_up(c, "out of memory")
		return {}
	}
	return item
}

// lifetime: the capture arena owns the locality reason like the capture diagnostic.
stay_local :: proc(c: ^Capture, reason: ..string) {
	if !c.failed && c.local == "" {c.local = cat(c, ..reason)}
}

@(private)
file_fact :: proc(c: ^Capture, path: string, item: Entry) {
	if path != "" && path[0] != '/' {
		start := 0
		for i in 0..=len(path) {
			if i < len(path) && path[i] != '/' {continue}
			if path[start:i] == ".." {stay_local(c, path, " is outside the project"); break}
			start = i+1
		}
		if item.linked && c.local == "" {stay_local(c, path, " is behind a symbolic link")}
	}
	switch item.kind {
	case .Missing:
		put_fact(c, cat(c, "absent:", path), "", item.witness)
	case .Regular:
		add_digest(c, cat(c, "file:", path), item.digest, item.witness)
	case .Directory:
		put_fact(c, cat(c, "directory:", path), "", item.witness)
	case .Unreadable:
	}
}

add_file :: proc(c: ^Capture, path: string) {
	item := entry_of(c, path)
	if item.kind == .Directory {problem_at(c, path, "expected a file")}
	file_fact(c, path, item)
}

add_required_file :: proc(c: ^Capture, path: string, tool := false) {
	item := entry_of(c, path, false, tool)
	if item.kind != .Regular {problem_at(c, path, "expected a regular file")}
	file_fact(c, path, item)
}

// lifetime: source text stays in the cache through the capture.
add_source :: proc(c: ^Capture, path: string, required := true) -> string {
	item := entry_of(c, path, true)
	if item.kind == .Directory || (required && item.kind != .Regular) {problem_at(c, path, "expected a source file")}
	file_fact(c, path, item)
	return item.text
}

// lifetime: directory names stay in the cache through the capture.
add_directory :: proc(c: ^Capture, dir: string, required := true) -> []string {
	item := entry_of(c, dir)
	if item.kind == .Regular || (required && item.kind != .Directory) {problem_at(c, dir, "expected a directory")}
	file_fact(c, dir, item)
	return item.names
}

@(private)
walk_tree :: proc(c: ^Capture, path: string, item: Entry, depth: int, tool: bool) {
	if c.failed {return}
	if depth > 128 {problem_at(c, path, "directory nesting or symlink cycle"); return}
	file_fact(c, path, item)
	if item.kind == .Directory {
		for name in item.names {
			child := join(c, path, name)
			next := entry_of(c, child, false, tool)
			walk_tree(c, child, next, depth+1, tool)
		}
	}
}

add_tree :: proc(c: ^Capture, path: string, required := true, tool := false) {
	previous := c.group
	if tool {
		c.group = cat(c, "tree:", path)
	}
	defer {
		if tool {delete(c.group, c.allocator)}
		c.group = previous
	}
	item := entry_of(c, path, false, tool)
	if required && item.kind == .Missing {problem_at(c, path, "input does not exist")}
	walk_tree(c, path, item, 0, tool)
}

@(private)
visit :: proc(c: ^Capture, path: string) -> bool {
	if c.failed || c.seen[path] {return false}
	if _, err := map_insert(&c.seen, path, true); err != nil {
		give_up(c, "out of memory")
		return false
	}
	return true
}

@(private)
clean_join :: proc(c: ^Capture, dir, name: string) -> string {
	path := join(c, dir, name)
	if c.failed {return ""}
	clean, err := os.clean_path(path, c.allocator)
	if err != nil {give_up(c, "cannot resolve input"); return ""}
	return clean
}

add_quint :: proc(c: ^Capture, spec: string, depth := 0) {
	if depth > 128 {problem_at(c, spec, "Quint import nesting or symlink cycle"); return}
	if !visit(c, spec) {return}
	text := add_source(c, spec)
	if c.failed {return}
	imports, err := formal.quint_source_imports(text, c.allocator)
	if err != nil {give_up(c, "out of memory"); return}
	defer delete(imports, c.allocator)
	for dependency in imports {
		if strings.has_prefix(dependency, "/") || strings.contains_any(dependency, "\\\x00") {
			problem_at(c, spec, "cannot resolve Quint import")
			return
		}
		path := clean_join(c, formal.path_dir(spec), cat(c, dependency, ".qnt"))
		add_quint(c, path, depth+1)
	}
}

add_lean :: proc(c: ^Capture, root, file: string, depth := 0, compiled_only := false) {
	defer if depth == 0 && !c.failed && c.lean_runs != "" && c.lean_toolchain && c.local == "" {
		stay_local(c, c.lean_runs_file, " runs Lean code that can name its file")
	}
	defer if depth == 0 && !c.failed && c.lean_effect != "" && c.lean_runs != "" {
		problem_at(c, c.lean_effect_file, cat(c, "Lean uses ", c.lean_effect, " and ", c.lean_runs_file, " runs ", c.lean_runs))
	}
	if depth > 128 {problem_at(c, file, "Lean import nesting or symlink cycle"); return}
	if !visit(c, file) {return}
	text := add_source(c, file)
	if c.failed {return}
	use, err := formal.lean_use(text, c.allocator)
	if err != nil {give_up(c, "out of memory"); return}
	if use.outside != "" {problem_at(c, file, cat(c, "Lean uses ", use.outside)); return}
	if use.effect != "" {
		if !compiled_only {problem_at(c, file, cat(c, "Lean uses ", use.effect)); return}
		if c.lean_effect == "" {c.lean_effect, c.lean_effect_file = use.effect, file}
	}
	if use.runs != "" && c.lean_runs == "" {c.lean_runs, c.lean_runs_file = use.runs, file}
	imports, certain, import_err := formal.lean_source_imports(text, c.allocator)
	if import_err != nil {give_up(c, "out of memory"); return}
	if !certain {problem_at(c, file, "cannot resolve Lean imports"); return}
	defer delete(imports, c.allocator)
	for module in imports {
		name_bytes, alloc_err := make([]byte, len(module), c.allocator)
		if alloc_err != nil {give_up(c, "out of memory"); return}
		for b, i in transmute([]byte)module {name_bytes[i] = '/' if b == '.' else b}
		name := string(name_bytes)
		path := clean_join(c, root, cat(c, name, ".lean"))
		item := entry_of(c, path, true)
		if item.kind == .Regular {
			add_lean(c, root, path, depth+1, compiled_only)
			continue
		}
		file_fact(c, path, item)
		dot := strings.index_byte(module, '.')
		first := module[:dot] if dot >= 0 else module
		if item.kind != .Missing || (first != "Init" && first != "Std" && first != "Lean" && first != "Lake") {
			problem_at(c, path, "cannot resolve Lean import")
		} else {
			c.lean_toolchain = true
		}
	}
}

// Calls report with borrowed paths for the regular files in this capture.
capture_files :: proc(c: Capture, report: proc(string)) {
	for fact in c.facts {
		if strings.has_prefix(fact.tag, "file:") {report(fact.tag[len("file:"):])}
	}
}

// lifetime: names belongs to the caller and borrows the text from the cache.
program_source_words :: proc(c: ^Capture, path, text: string, names: ^[dynamic]string, reject_timestamp: bool) {
	words, timestamp, err := formal.program_words(text, c.allocator)
	if err != nil {give_up(c, "out of memory"); return}
	defer delete(words, c.allocator)
	if timestamp && reject_timestamp {problem_at(c, path, "ODIN_COMPILE_TIMESTAMP"); return}
	if _, push := append(names, ..words); push != nil {give_up(c, "out of memory")}
}

@(private)
foreign_input :: proc(c: ^Capture, path: string) {
	item := entry_of(c, path)
	if item.kind == .Directory {
		walk_tree(c, path, item, 0, false)
		return
	}
	if c.link && item.kind == .Regular {
		if strings.has_suffix(path, ".asm") || strings.has_suffix(path, ".s") || strings.has_suffix(path, ".S") {
			problem_at(c, path, "assembler source can include other files")
			return
		}
		if foreign_thin_archive(path, c.allocator) {
			problem_at(c, path, "thin archive names other files")
			return
		}
	}
	file_fact(c, path, item)
}

// lifetime: path and the file facts are borrowed for this call.
capture_covers :: proc(c: ^Capture, path: string) -> bool {
	if c.covered == nil {
		resolved, err := make(map[string]bool, len(c.facts), c.allocator)
		if err != nil {return false}
		c.covered = resolved
		for fact in c.facts {
			if !strings.has_prefix(fact.tag, "file:") {continue}
			absolute, path_err := os.get_absolute_path(fact.tag[len("file:"):], c.allocator)
			if path_err != nil {continue}
			if c.covered[absolute] {
				delete(absolute, c.allocator)
				continue
			}
			if _, insert_err := map_insert(&c.covered, absolute, true); insert_err != nil {
				delete(absolute, c.allocator)
				return false
			}
		}
	}
	return c.covered[path]
}

// Adds a tool tree and collects the system library names of its Odin files. Each file is read once.
// lifetime: names belongs to the caller and borrows the text from the cache.
add_tree_words :: proc(c: ^Capture, path: string, names: ^[dynamic]string) {
	program_tree_words(c, path, names)
	add_tree(c, path, tool = true)
}

// lifetime: names belongs to the caller and borrows the text from the cache.
@(private)
program_tree_words :: proc(c: ^Capture, path: string, names: ^[dynamic]string, depth := 0) {
	if c.failed {return}
	is_source := strings.has_suffix(path, ".odin")
	item := entry_of(c, path, is_source, tool = true)
	if c.failed {return}
	if depth > 128 {problem_at(c, path, "directory nesting or symlink cycle"); return}
	switch item.kind {
	case .Directory:
		for name in item.names {
			program_tree_words(c, join(c, path, name), names, depth+1)
		}
	case .Regular:
		if is_source {program_source_words(c, path, item.text, names, false)}
	case .Missing, .Unreadable:
	}
}

add_link_file :: proc(c: ^Capture, path: string) {
	if entry_of(c, path).kind != .Regular {problem_at(c, path, "expected a link input"); return}
	foreign_input(c, path)
}

add_link_candidate :: proc(c: ^Capture, path: string) {
	if entry_of(c, path).kind == .Directory {problem_at(c, path, "expected a library file"); return}
	foreign_input(c, path)
}
