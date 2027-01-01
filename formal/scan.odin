package formal

// One scanner per language. Each yields words and single bytes and skips comments and strings,
// so a word in a comment or a string is never taken for code.
//
// Ownership: every string of a result borrows the scanned text; arrays live in the given
// allocator. An allocation failure is returned and the result is empty.

import "core:mem"
import "core:strings"

Token :: struct {
	text:  string, // a word, one byte, or the content of a string
	quote: bool,   // the content of a string
	start: int,
	interpolated: bool,
}

@(private)
Language :: enum {
	Quint,
	Lean,
	Odin,
}

@(private)
word_byte :: proc(c: u8, language: Language) -> bool {
	switch {
	case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9', c == '_':
		return true
	case c >= 0x80, c == '\'':
		return language == .Lean && c != '\''
	}
	return false
}

// lifetime: the tokens borrow text.
@(private)
tokens :: proc(text: string, language: Language, allocator: mem.Allocator) -> (out: [dynamic]Token, err: mem.Allocator_Error) {
	list := make([dynamic]Token, allocator) or_return
	published := false
	defer if !published {delete(list)}
	i := 0
	// Each frame is an interpolated string. Zero braces means literal text.
	braces: [16]int
	level := 0
	scan: for i < len(text) {
		if level > 0 && braces[level-1] == 0 {
			start := i
			for i < len(text) && text[i] != '"' && text[i] != '{' {
				if text[i] == '\\' && i+1 < len(text) {i += 1}
				i += 1
			}
			append(&list, Token{text[start:i], true, start, true}) or_return
			if i == len(text) {break}
			if text[i] == '"' {
				level -= 1
			} else {
				braces[level-1] = 1
				append(&list, Token{"{", false, i, false}) or_return
			}
			i += 1
			continue
		}
		c := text[i]
		next := text[i + 1] if i + 1 < len(text) else 0
		line_comment := (language == .Lean && c == '-' && next == '-') || (language != .Lean && c == '/' && next == '/')
		block_open := (language == .Lean && c == '/' && next == '-') || (language != .Lean && c == '/' && next == '*')
		switch {
		case language == .Lean && c == '"' && lean_interpolation_prefix(list[:], i):
			if level == len(braces) {break scan}
			braces[level] = 0
			level += 1
			i += 1
		case level > 0 && (c == '{' || c == '}'):
			braces[level-1] += 1 if c == '{' else -1
			append(&list, Token{text[i:i+1], false, i, false}) or_return
			i += 1
		case line_comment:
			for i < len(text) && text[i] != '\n' && (language != .Quint || text[i] != '\r') {i += 1}
		case block_open:
			depth := 1
			i += 2
			for i < len(text) && depth > 0 {
				d := text[i]
				n := text[i + 1] if i + 1 < len(text) else 0
				if (language == .Lean && d == '-' && n == '/') || (language != .Lean && d == '*' && n == '/') {
					depth -= 1
					i += 2
				} else if language == .Lean && d == '/' && n == '-' {
					depth += 1
					i += 2
				} else if language == .Odin && d == '/' && n == '*' {
					depth += 1
					i += 2
				} else {
					i += 1
				}
			}
		case c == '"' || (c == '`' && language == .Odin):
			start := i + 1
			i += 1
			for i < len(text) && text[i] != c {
				if text[i] == '\\' && c == '"' && language != .Quint {i += 1}
				i += 1
			}
			end := min(i, len(text))
			append(&list, Token{text[start:end], true, start - 1, false}) or_return
			i += 1
		case c == '\'' && (language == .Odin || language == .Lean):
			// A rune/character literal; in Lean only consume when a closing quote exists on this line.
			j := i + 1
			for j < len(text) && text[j] != '\'' && text[j] != '\n' {
				if text[j] == '\\' {j += 1}
				j += 1
			}
			if language == .Odin || (j < len(text) && text[j] == '\'') {
				i = j + 1
			} else {
				append(&list, Token{text[i:i + 1], false, i, false}) or_return
				i += 1
			}
		case word_byte(c, language):
			start := i
			for i < len(text) && (word_byte(text[i], language) || (language == .Lean && text[i] == '\'')) {
				if language == .Lean && strings.has_prefix(text[i:], "«") {
					end := strings.index(text[i+len("«"):], "»")
					i = len(text) if end < 0 else i + len("«") + end + len("»")
				} else {
					i += 1
				}
			}
			append(&list, Token{text[start:i], false, start, false}) or_return
		case c == ' ' || c == '\t' || c == '\r' || c == '\n':
			i += 1
		case:
			append(&list, Token{text[i:i + 1], false, i, false}) or_return
			i += 1
		}
	}
	if level > 0 {append(&list, Token{start = i}) or_return}
	published = true
	return list, nil
}

@(private)
lean_interpolation_prefix :: proc(list: []Token, quote: int) -> bool {
	if len(list) < 2 {return false}
	bang, prefix := list[len(list)-1], list[len(list)-2]
	return is_word(bang, "!") && bang.start == quote-1 &&
	       !prefix.quote && prefix.start + len(prefix.text) == bang.start &&
	       has({"s", "m", "f"}, prefix.text)
}

@(private)
is_word :: proc(t: Token, word: string) -> bool {
	return !t.quote && t.text == word
}

// "from" is reserved in Quint. Its following string names a source file.
// Paths borrow the same text that the caller copies into the run directory.
quint_source_imports :: proc(text: string, allocator: mem.Allocator) -> (imports: []string, err: mem.Allocator_Error) {
	list := tokens(text, .Quint, allocator) or_return
	defer delete(list)
	paths := make([dynamic]string, allocator) or_return
	defer delete(paths)
	for i := 1; i < len(list); i += 1 {
		if is_word(list[i-1], "from") && list[i].quote {append(&paths, list[i].text) or_return}
	}
	result := make([]string, len(paths), allocator) or_return
	copy(result, paths[:])
	return result, nil
}

Quint_Module :: struct {
	name:    string,
	actions: []string,
	values:  []string,
	runs:    []string, // without parameters
}

// Declarations are taken at depth one of a module; a word after a dot is none.
scan_quint :: proc(text: string, allocator: mem.Allocator) -> (modules: []Quint_Module, err: mem.Allocator_Error) {
	list := tokens(text, .Quint, allocator) or_return
	defer delete(list)
	out := make([dynamic]Quint_Module, allocator) or_return
	actions := make([dynamic]string, allocator) or_return
	values := make([dynamic]string, allocator) or_return
	runs := make([dynamic]string, allocator) or_return
	published := false
	defer if !published {
		for m in out {
			delete(m.actions, allocator)
			delete(m.values, allocator)
			delete(m.runs, allocator)
		}
		delete(out)
		delete(actions)
		delete(values)
		delete(runs)
	}
	depth := 0
	module_depth := -1
	name := ""
	flush :: proc(out: ^[dynamic]Quint_Module, name: string, actions, values, runs: ^[dynamic]string, allocator: mem.Allocator) -> mem.Allocator_Error {
		m := Quint_Module{name = name}
		committed := false
		defer if !committed {
			delete(m.actions, allocator)
			delete(m.values, allocator)
			delete(m.runs, allocator)
		}
		m.actions = clone_strings(actions[:], allocator) or_return
		m.values = clone_strings(values[:], allocator) or_return
		m.runs = clone_strings(runs[:], allocator) or_return
		append(out, m) or_return
		committed = true
		clear(actions)
		clear(values)
		clear(runs)
		return nil
	}
	for i := 0; i < len(list); i += 1 {
		t := list[i]
		if is_word(t, "{") {
			depth += 1
			continue
		}
		if is_word(t, "}") {
			depth -= 1
			if module_depth >= 0 && depth == module_depth {
				flush(&out, name, &actions, &values, &runs, allocator) or_return
				module_depth = -1
			}
			continue
		}
		if i > 0 && is_word(list[i - 1], ".") {continue}
		if is_word(t, "module") && module_depth < 0 && i + 1 < len(list) {
			name = list[i + 1].text
			module_depth = depth
			i += 1
			continue
		}
		if module_depth < 0 || depth != module_depth + 1 || i + 1 >= len(list) {continue}
		declared := list[i + 1].text
		switch {
		case is_word(t, "action"):
			append(&actions, declared) or_return
		case is_word(t, "val") || is_word(t, "def") || is_word(t, "invariant"):
			append(&values, declared) or_return
		case is_word(t, "temporal"):
			continue
		case is_word(t, "run"):
			if i + 2 >= len(list) || !is_word(list[i + 2], "(") {
				append(&runs, declared) or_return
			}
		case:
			continue
		}
		i += 1
	}
	if module_depth >= 0 {
		flush(&out, name, &actions, &values, &runs, allocator) or_return
	}
	delete(actions)
	delete(values)
	delete(runs)
	published = true
	// safety: the result lives in the caller's arena or the command arena and is never deleted alone
	return out[:], nil
}

@(private)
clone_strings :: proc(items: []string, allocator: mem.Allocator) -> (out: []string, err: mem.Allocator_Error) {
	copy_of := make([]string, len(items), allocator) or_return
	copy(copy_of, items)
	return copy_of, nil
}

Lean_File :: struct {
	theorem:   bool,
	exports:   []string, // names raven_*
	namespace: string,
}

scan_lean :: proc(text: string, allocator: mem.Allocator) -> (file: Lean_File, err: mem.Allocator_Error) {
	list := tokens(text, .Lean, allocator) or_return
	defer delete(list)
	exports := make([dynamic]string, allocator) or_return
	published := false
	defer if !published {delete(exports)}
	attr_depth := 0
	for t, i in list {
		if is_word(t, "[") && i > 0 && (is_word(list[i - 1], "@") || is_word(list[i - 1], "attribute")) {
			attr_depth += 1
			continue
		}
		if attr_depth > 0 {
			if is_word(t, "[") {
				attr_depth += 1
			} else if is_word(t, "]") {
				attr_depth -= 1
			}
		}
		if is_word(t, "theorem") || is_word(t, "lemma") {file.theorem = true}
		if is_word(t, "namespace") && file.namespace == "" && i + 1 < len(list) {
			// A dotted name is one word followed by dots and words without blanks.
			end := list[i + 1].start + len(list[i + 1].text)
			j := i + 2
			for j + 1 < len(list) && list[j].start == end && list[j].text == "." {
				end = list[j + 1].start + len(list[j + 1].text)
				j += 2
			}
			file.namespace = text[list[i + 1].start:end]
		}
		// `export raven_x` inside an attribute list: the word after `export` starts with raven_.
		if attr_depth > 0 && is_word(t, "export") && i + 1 < len(list) && strings.has_prefix(list[i + 1].text, "raven_") {
			if !contains(exports[:], list[i + 1].text) {
				append(&exports, list[i + 1].text) or_return
			}
		}
	}
	file.exports = exports[:]
	published = true
	return
}

@(private)
contains :: proc(items: []string, item: string) -> bool {
	for s in items {
		if s == item {return true}
	}
	return false
}

Odin_File :: struct {
	package_name:     string,
	imports_quint:    bool,
	bindings_library: string, // "" when it is no generated bindings file
	link_names:       []string,
	codegen:          bool,
	models:           []string, // words ending in .qnt, comments included
}

BINDINGS_HEADER :: "// Generated by raven-lean bindings from "
CODEGEN_HEADER :: "// Code generated by raven-quint codegen"

@(private)
model_byte :: proc(c: u8) -> bool {
	switch c {
	case ' ', '\t', '\r', '\n', '"', '\'', '`', '(', ')', ',', ';', ':', '=', '<', '>', '|', '[', ']', '{', '}':
		return false
	}
	return true
}

scan_odin :: proc(text: string, allocator: mem.Allocator) -> (file: Odin_File, err: mem.Allocator_Error) {
	list := tokens(text, .Odin, allocator) or_return
	defer delete(list)
	link_names := make([dynamic]string, allocator) or_return
	models := make([dynamic]string, allocator) or_return
	published := false
	defer if !published {
		delete(link_names)
		delete(models)
	}
	if strings.has_prefix(text, BINDINGS_HEADER) {
		rest := text[len(BINDINGS_HEADER):]
		word := rest[:strings.index_byte(rest, ' ')] if strings.index_byte(rest, ' ') >= 0 else rest
		if strings.has_suffix(word, ".exports.json") {
			file.bindings_library = word[:len(word) - len(".exports.json")]
		}
	}
	file.codegen = strings.has_prefix(text, CODEGEN_HEADER)
	for t, i in list {
		if is_word(t, "package") && file.package_name == "" && i + 1 < len(list) {
			file.package_name = list[i + 1].text
		}
		if is_word(t, "import") {
			// `import "path"`, `import alias "path"` or `foreign import name "path"`.
			j := i + 1
			if j < len(list) && !list[j].quote {j += 1}
			if j < len(list) && list[j].quote {
				path := list[j].text
				if path == "quint-odin" || strings.has_suffix(path, "/quint-odin") || strings.has_suffix(path, ":quint-odin") {
					file.imports_quint = true
				}
			}
		}
		if is_word(t, "link_name") && i + 2 < len(list) && list[i + 2].quote {
			append(&link_names, list[i + 2].text) or_return
		}
	}
	// Model names are read from the raw text, comments included.
	for i := 0; i < len(text); {
		if !model_byte(text[i]) {
			i += 1
			continue
		}
		start := i
		for i < len(text) && model_byte(text[i]) {i += 1}
		word := strings.trim_right(text[start:i], ".")
		if strings.has_suffix(word, ".qnt") && len(word) > 4 && !contains(models[:], word) {
			append(&models, word) or_return
		}
	}
	file.link_names = link_names[:]
	file.models = models[:]
	published = true
	return
}

Extraction :: struct {
	found:  bool,
	source: string,
	flags:  []string,
}

// The header of a file written by `raven ir extract-quint` or `extract-lean`. An option line
// this does not know is given to the checker as a flag, which refuses it: stale, never current.
scan_extraction :: proc(text: string, allocator: mem.Allocator) -> (e: Extraction, err: mem.Allocator_Error) {
	prefix := ""
	switch {
	case strings.has_prefix(text, "// raven-ir extract-quint "):
		prefix = "// "
	case strings.has_prefix(text, "-- raven-ir extract-lean "):
		prefix = "-- "
	case:
		return
	}
	flags := make([dynamic]string, allocator) or_return
	published := false
	defer if !published {delete(flags)}
	e.found = true
	rest := text
	for {
		line, ok := strings.split_lines_iterator(&rest)
		if !ok || !strings.has_prefix(line, prefix) {break}
		body := line[len(prefix):]
		key, value := body, ""
		if colon := strings.index(body, ": "); colon > 0 {
			key, value = body[:colon], body[colon + 2:]
		}
		switch {
		case strings.has_prefix(body, "raven-ir "), strings.has_prefix(body, "GENERATED "), key == "source-file", key == "body-sha256":
		case key == "source":
			e.source = value
		case key == "explicit-bounds", key == "check-invariants" && value == "false":
		case key == "faults":
			append(&flags, "--fragment=advanced") or_return
			if strings.has_suffix(value, "invariants: checked") {
				append(&flags, "--check-invariants") or_return
			}
		case key == "fragment" && value == "advanced":
			append(&flags, "--fragment=advanced") or_return
		case key == "check-invariants" && value == "true":
			append(&flags, "--check-invariants") or_return
		case key == "overflow-default":
			if value == "checked" {
				append(&flags, "--checked") or_return
			}
		case key == "cli-bounds":
			words := value
			for {
				word, more := strings.split_iterator(&words, " ")
				if !more {break}
				if word == "" {continue}
				append(&flags, "--quint-bound", word) or_return
			}
		case:
			append(&flags, strings.concatenate({"--unknown-header-", key}, allocator) or_return) or_return
		}
	}
	e.flags = flags[:]
	published = true
	return
}
