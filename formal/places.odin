package formal

import "core:mem"
import "core:slice"
import "core:strings"

Place_Reason :: enum {Invalid, Tamper, Coverage, Control, Release}
Declared_Place :: struct {key: string, count: int, reason: Place_Reason, why: string}
Outside_Config :: struct {starters: []string, places: []Declared_Place}
Place :: struct {key, words: string, line: int}
Place_State :: enum {Declared, New, Changed, Stale}
Place_Verdict :: struct {key: string, state: Place_State, found, declared: int, first: Place}

compare_places :: proc(found: []Place, declared: []Declared_Place, allocator: mem.Allocator) -> (out: []Place_Verdict, err: mem.Allocator_Error) {
	verdicts := make([dynamic]Place_Verdict, allocator) or_return
	indexes, indexes_err := make(map[string]int, len(declared)+len(found), allocator)
	if indexes_err != nil {return nil, indexes_err}
	defer delete(indexes)
	for entry in declared {
		map_insert(&indexes, entry.key, len(verdicts)) or_return
		append(&verdicts, Place_Verdict{key = entry.key, declared = entry.count}) or_return
	}
	for place in found {
		key := place.key
		path, sep, _ := strings.partition(key, "::")
		i, known := indexes[key]
		if !known && sep != "" {i, known = indexes[path]; if known && verdicts[i].declared > 0 {key = path} else {known = false}}
		if !known {
			i = len(verdicts)
			map_insert(&indexes, key, i) or_return
			append(&verdicts, Place_Verdict{key = key}) or_return
		}
		if verdicts[i].found == 0 {verdicts[i].first = place}
		verdicts[i].found += 1
	}
	for &v in verdicts {
		switch {
		case v.found == v.declared: v.state = .Declared
		case v.found == 0: v.state = .Stale
		case v.declared == 0: v.state = .New
		case: v.state = .Changed
		}
	}
	slice.sort_by(verdicts[:], proc(a, b: Place_Verdict) -> bool {return a.key < b.key})
	return verdicts[:], nil // safety: the caller's arena owns the verdicts; the returned slice borrows them.
}

@(private)
Place_Tool :: enum {None, Quint, Lean, Lake, Veil}
@(private)
Place_Binding :: struct {tool: Place_Tool, line: int}
@(private)
Place_Word :: struct {text: string, start, end: int}

@(private)
place_word_byte :: proc(b: byte) -> bool {
	return word_byte(b, .Quint) || b == '.' || b == '/' || b == ':' || b == '-'
}

@(private)
place_word :: proc(text: string, start: int) -> Place_Word {
	i := start
	for i < len(text) && place_word_byte(text[i]) {i += 1}
	return {text[start:i], start, i}
}

@(private)
place_last :: proc(word: string) -> string {
	i := max(strings.last_index_byte(word, '.'), strings.last_index_byte(word, '/'))
	return word[i+1:]
}

@(private)
place_tool :: proc(word: string) -> Place_Tool {
	switch {
	case strings.equal_fold(word, "quint"), strings.equal_fold(word, "raven-quint"): return .Quint
	case strings.equal_fold(word, "lean"), strings.equal_fold(word, "raven-lean"): return .Lean
	case strings.equal_fold(word, "lake"): return .Lake
	case strings.equal_fold(word, "veil"): return .Veil
	}
	return .None
}

@(private)
place_environment :: proc(word: string) -> Place_Tool {
	switch word {
	case "RAVEN_TOOL_LEAN": return .Lean
	case "RAVEN_TOOL_QUINT": return .Quint
	}
	return .None
}

@(private)
place_version :: proc(word: string) -> bool {
	return word == "--version" || word == "--help" || word == "-v" || word == "version"
}

@(private)
place_action :: proc(tool: Place_Tool, word: string) -> bool {
	switch tool {
	case .Quint:
		return slice.contains(([]string{"test", "run", "verify", "simulate", "refute", "check", "typecheck", "compile", "codegen", "check-codegen"}), word)
	case .Lean:
		return slice.contains(([]string{"prove", "olean", "audit", "audit-file", "bindings", "build", "run"}), word) ||
		       strings.has_suffix(word, ".lean") || (len(word) > 1 && word[0] == '-' && !place_version(word))
	case .Lake: return slice.contains(([]string{"build", "env", "exe", "test", "lean"}), word)
	case .Veil: return word == "install"
	case .None: return false
	}
	return false
}

@(private)
place_space :: proc(c: byte) -> bool {return c == ' ' || c == '\t' || c == '\r' || c == '\n'}

@(private)
place_left :: proc(text: string, end: int) -> int {
	i := end
	for i > 0 && place_space(text[i-1]) {i -= 1}
	return i
}

@(private)
place_callee :: proc(text: string, opening: int) -> Place_Word {
	end := place_left(text, opening)
	start := end
	for start > 0 && (word_byte(text[start-1], .Quint) || text[start-1] == '.') {start -= 1}
	return {text[start:end], start, end}
}

@(private)
place_action_start :: proc(text: string, end: int, bound: bool) -> int {
	i := end
	continued := false
	for i < len(text) {
		c := text[i]
		switch {
		case c == ',' || c == '\\': continued = true
		case c == '\n': if !continued {return i}
		case place_space(c) || c == '"' || c == '\'':
		case bound && strings.has_prefix(text[i:], ".strip()"): i += len(".strip()")-1
		case bound && (c == ')' || c == ']' || c == '}' || c == '$' || c == '{'):
		case bound && (c == 'f' || c == 'r') && i+1 < len(text) && (text[i+1] == '"' || text[i+1] == '\''):
		case: return i
		}
		i += 1
	}
	return i
}

@(private)
place_blank :: proc(data: []byte, lo, hi: int) {
	for i in lo..<hi {if data[i] != '\n' {data[i] = ' '}}
}

@(private)
place_quote_end :: proc(text: string, start, width: int) -> int {
	i := start+width
	for i < len(text) {
		if strings.has_prefix(text[i:], text[start:start+width]) {return i+width}
		if width == 1 && text[i] == '\n' {return i}
		i += 2 if text[i] == '\\' && i+1 < len(text) else 1
	}
	return i
}

@(private)
Place_Lex :: struct {
	text, structure: string,
	up, ends: []int,
}

@(private)
place_lex :: proc(text: string, python, toml: bool, allocator: mem.Allocator) -> (out: Place_Lex, err: mem.Allocator_Error) {
	clean := make([]byte, len(text), allocator) or_return
	structure := make([]byte, len(text), allocator) or_return
	copy(clean, text)
	copy(structure, text)
	for i := 0; i < len(text); {
		c := text[i]
		if c == '#' && (python || i == 0 || place_space(text[i-1])) {
			end := strings.index_byte(text[i:], '\n')
			end = len(text) if end < 0 else i+end
			place_blank(clean, i, end)
			place_blank(structure, i, end)
			i = end
		} else if c == '"' || c == '\'' {
			triple := i+2 < len(text) && c == text[i+1] && c == text[i+2]
			if triple && toml {
				// A mise multiline task is a shell script.
				i += 3
				continue
			}
			width := 3 if triple && python else 1
			end := place_quote_end(text, i, width)
			if python {
				left := i
				for left > 0 && i-left < 2 && (strings.index_byte("rRbBfFuU", text[left-1]) >= 0) {left -= 1}
				line_start := strings.last_index_byte(text[:left], '\n')+1
				docstring := triple && strings.trim_space(text[line_start:left]) == ""
				if docstring {place_blank(clean, left, end)}
				place_blank(structure, left, end)
				if !docstring {structure[i] = c; structure[end-1] = c}
			}
			i = end
		} else {i += 1}
	}
	up := make([]int, len(text)+1, allocator) or_return
	ends := make([]int, len(text), allocator) or_return
	top := -1
	for c, i in structure {
		up[i] = top
		ends[i] = -1
		if (strings.index_byte("([{", c) >= 0) {top = i}
		if top >= 0 && (strings.index_byte(")]}", c) >= 0) {ends[top] = i; top = up[top]}
	}
	up[len(text)] = top
	return {string(clean), string(structure), up, ends}, nil
}

@(private)
place_unit :: proc(line: string, previous: string, python, toml: bool) -> string {
	if python {
		for head in ([]string{"async def ", "def ", "class "}) {
			if strings.has_prefix(line, head) {
				end := len(head)
				for end < len(line) && word_byte(line[end], .Quint) {end += 1}
				return line[len(head):end]
			}
		}
		if line != "" && !place_space(line[0]) && !(strings.index_byte(")]}", line[0]) >= 0) {return ""}
	}
	if toml && strings.has_prefix(line, "[") {
		if strings.has_prefix(line, "[tasks.") {
			name := line[len("[tasks."):]
			if len(name) > 0 && (name[0] == '"' || name[0] == '\'') {
				end := place_quote_end(name, 0, 1)
				if end > 1 && name[end-1] == name[0] {return name[1:end-1]}
			} else {
				end := 0
				for end < len(name) && (word_byte(name[end], .Quint) || name[end] == '-') {end += 1}
				if end > 0 {return name[:end]}
			}
		}
		// A non-task table resets a task scope. A shell test begins with "[ ".
		end := strings.index_byte(line, ']')
		if len(line) > 1 && end > 1 && !place_space(line[1]) && strings.trim_space(line[end+1:]) == "" {return ""}
	}
	return previous
}

@(private)
place_assignment :: proc(line: string, first: int) -> (name: string, tool: Place_Tool) {
	start := first
	for head in ([]string{"local ", "export ", "readonly "}) {
		if strings.has_prefix(line[start:], head) {start += len(head); break}
	}
	word := place_word(line, start)
	if !test_identifier(word.text) {return}
	rhs := strings.trim_space(line[word.end:])
	if rhs == "" || rhs[0] != '=' || strings.has_prefix(rhs, "==") {return}
	rhs = strings.trim_space(rhs[1:])
	if strings.has_prefix(rhs, "[") {return word.text, .None}
	lookup := false
	for i := 0; i < len(rhs); {
		w := place_word(rhs, i)
		if w.end == i {i += 1; continue}
		i = w.end
		if env := place_environment(w.text); env != .None {return word.text, env}
		last := place_last(w.text)
		if lookup {
			if t := place_tool(last); t != .None {return word.text, t}
			lookup = false
		}
		lookup = last == "which"
	}
	return word.text, .None
}

@(private)
place_command :: proc(callee: string, variadic: map[string]bool) -> bool {
	name := place_last(callee)
	return slice.contains(([]string{"run", "call", "check_call", "check_output", "Popen"}), name) || variadic[name]
}

@(private)
place_variadics :: proc(lex: Place_Lex, allocator: mem.Allocator) -> (out: map[string]bool, err: mem.Allocator_Error) {
	names, names_err := make(map[string]bool, 8, allocator)
	if names_err != nil {return nil, names_err}
	for i := 0; i < len(lex.structure); {
		w := place_word(lex.structure, i)
		if w.end == i {i += 1; continue}
		i = w.end
		if w.text != "def" {continue}
		rest := strings.trim_left_space(lex.structure[i:])
		name := place_word(rest, 0)
		parameters := strings.trim_left_space(rest[name.end:])
		if !strings.has_prefix(parameters, "(") {continue}
		open := len(lex.structure)-len(parameters)
		end := lex.ends[open]
		if end < 0 {continue}
		for c, j in lex.structure[open+1:end] {
			k := open+1+j
			if c != '*' || lex.up[k] != open || k+1 >= end || !word_byte(lex.structure[k+1], .Quint) {continue}
			left := place_left(lex.structure, k)
			if left == open+1 || lex.structure[left-1] == ',' {map_insert(&names, name.text, true) or_return; break}
		}
	}
	return names, nil
}

@(private)
place_dynamic_arg :: proc(text: string, end: int) -> bool {
	rest := strings.trim_left_space(text[end:])
	if !strings.has_prefix(rest, ",") {return false}
	arg := strings.trim_left_space(rest[1:])
	if arg == "" || (strings.index_byte("\"')]} ", arg[0]) >= 0) {return false}
	word := place_word(arg, 0)
	tail := strings.trim_left_space(arg[word.end:])
	return !strings.has_prefix(tail, "=") || strings.has_prefix(tail, "==")
}

@(private)
place_wrapped :: proc(lex: Place_Lex, word: Place_Word, quoted: bool) -> (start, end, opening: int, made: bool) {
	start, end, opening = word.start, word.end, lex.up[word.start]
	if quoted {
		start -= 1
		end += 1
		if opening >= 0 && lex.structure[opening] == '(' {
			callee := place_callee(lex.structure, opening)
			made = callee.text != "" && place_last(callee.text) != "which"
		}
	}
	for opening >= 0 {
		right := len(lex.text)-len(strings.trim_left_space(lex.text[end:]))
		for strings.has_prefix(lex.text[right:], ".strip()") {
			right += len(".strip()")
			right = len(lex.text)-len(strings.trim_left_space(lex.text[right:]))
		}
		callee := place_callee(lex.structure, opening)
		if lex.ends[opening] != right || callee.text == "" {break}
		if lex.structure[opening] != '(' && lex.structure[opening] != '[' {break}
		start, end, opening = callee.start, right+1, lex.up[opening]
	}
	return
}

@(private)
place_python_tail :: proc(lex: Place_Lex, w: Place_Word, variadic: map[string]bool, quoted, direct: bool) -> bool {
	start, end, opening, made := place_wrapped(lex, w, quoted)
	if opening < 0 || !place_dynamic_arg(lex.text, end) {return false}
	head := strings.trim_space(lex.text[opening+1:start])
	if made && head != "" {return false}
	switch lex.structure[opening] {
	case '[':
		return (quoted && direct) || head == "" || strings.has_suffix(head, "\"--\",") || strings.has_suffix(head, "'--',")
	case '(':
		callee := place_callee(lex.structure, opening)
		if callee.text == "" {return quoted && direct}
		prefix := strings.trim_right_space(lex.structure[:callee.start])
		if strings.has_suffix(prefix, "def") && (len(prefix) == 3 || !word_byte(prefix[len(prefix)-4], .Quint)) {return false}
		return place_command(callee.text, variadic)
	}
	return false
}

scan_places :: proc(path, text: string, starters: []string, allocator: mem.Allocator) -> (out: []Place, err: mem.Allocator_Error) {
	python := strings.has_suffix(path, ".py")
	toml := strings.has_suffix(path, ".toml")
	lex := place_lex(text, python, toml, allocator) or_return
	variadic: map[string]bool
	if python {variadic = place_variadics(lex, allocator) or_return}
	top, top_err := make(map[string]Place_Binding, 8, allocator)
	if top_err != nil {return nil, top_err}
	local, local_err := make(map[string]Place_Binding, 8, allocator)
	if local_err != nil {return nil, local_err}
	list := make([dynamic]Place, allocator) or_return
	unit, key := "", path
	line_no, line_end := 0, -1
	for i := 0; i < len(text); {
		if i > line_end {
			line_start := line_end+1
			line_end = strings.index_byte(lex.text[line_start:], '\n')
			line_end = len(text) if line_end < 0 else line_start+line_end
			line_no += 1
			line := lex.text[line_start:line_end]
			new_unit := place_unit(lex.structure[line_start:line_end] if python else line, unit, python, toml)
			if new_unit != unit {
				clear(&local)
				unit = new_unit
				key = path
				if unit != "" {key = cat(allocator, path, "::", unit) or_return}
			}
			first := len(line)-len(strings.trim_left_space(line))
			if name, tool := place_assignment(line, first); name != "" {
				scope := &top if unit == "" else &local
				map_insert(scope, name, Place_Binding{tool, line_no}) or_return
			}
		}
		w := place_word(lex.text, i)
		if w.end == i {i += 1; continue}
		i = w.end
		word := w.text
		last := place_last(word)
		quoted := w.start > 0 && w.end < len(text) && (strings.index_byte("\"'", text[w.start-1]) >= 0) && text[w.end] == text[w.start-1]
		dollar := w.start > 0 && text[w.start-1] == '$' || w.start > 1 && text[w.start-2:w.start] == "${"
		direct := place_tool(last)
		filename := strings.has_suffix(word, ".lean") || strings.has_suffix(word, ".qnt") || strings.has_suffix(word, ".py")
		if filename {direct = .None}
		hit := word == "apalache-mc" || word == "tlc2.TLC" ||
		       slice.contains(starters, strings.trim_prefix(word, "./"))
		if !hit && direct != .None && !dollar {
			next := place_word(lex.text, place_action_start(lex.text, w.end, false))
			hit = place_action(direct, next.text)
			if !hit && quoted && python && place_dynamic_arg(lex.text, w.end+1) {
				o := lex.up[w.start]
				hit = o >= 0 && (lex.structure[o] == '[' || (lex.structure[o] == '(' &&
				      (place_callee(lex.structure, o).text == "" || place_command(place_callee(lex.structure, o).text, variadic))))
			}
		}
		if !hit {
			bound := place_environment(last)
			if bound != .None && !python && !dollar {bound = .None}
			if bound == .None && python && strings.index_byte(word, '/') < 0 {
				if !quoted || (lex.up[w.start] >= 0 && place_callee(lex.structure, lex.up[w.start]).text != "") {
					bound = place_tool(last)
				}
			}
			if bound == .None && test_identifier(word) && (dollar || (python && !quoted)) {
				binding, known := local[word]
				if !known || binding.line == line_no {binding = top[word]}
				if binding.line < line_no {bound = binding.tool}
			}
			if bound != .None {
				next := place_word(lex.text, place_action_start(lex.text, w.end, true))
				hit = place_action(bound, next.text) ||
				      (python && !place_version(next.text) && place_python_tail(lex, w, variadic, quoted, direct != .None))
			}
		}
		if hit {
			words := strings.trim_space(text[w.start:line_end])
			append(&list, Place{key, words, line_no}) or_return
		}
	}
	return list[:], nil // safety: the caller's arena owns the places; the returned slice borrows them.
}
