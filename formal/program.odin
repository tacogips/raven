package formal

import "core:mem"
import "core:slice"
import "core:strings"

Builtin_Call :: struct {
	callee, variable: string,
}

Selected_Name :: struct {
	path, member: string,
}

// The allocator owns the containers. All source words borrow the scanned text.
Program_File :: struct {
	start, word: string,
	names: []string,
	calls: []Builtin_Call,
	plain: map[string]bool,
	selected: []Selected_Name,
	second, second_word: string,
}

is_test_file :: proc(path: string) -> bool {
	return strings.has_suffix(path, "_test.odin")
}

program_file_destroy :: proc(f: ^Program_File, allocator: mem.Allocator) {
	delete(f.names, allocator)
	delete(f.calls, allocator)
	delete(f.plain)
	delete(f.selected, allocator)
	f^ = {}
}

@(private)
identifier :: proc(t: Token) -> bool {
	return !t.quote && len(t.text) > 0 && word_byte(t.text[0], .Odin) &&
	       !(t.text[0] >= '0' && t.text[0] <= '9')
}

@(private)
program_depth :: proc(t: Token) -> int {
	if !t.quote {
		switch t.text {
		case "(", "[", "{": return 1
		case ")", "]", "}": return -1
		}
	}
	return 0
}

@(private)
file_private :: proc(list: []Token, i: int) -> bool {
	if i+1 >= len(list) || !is_word(list[i+1], "(") {return false}
	depth := 1
	for j := i+2; j < len(list) && depth > 0; j += 1 {
		if depth == 1 && j+2 < len(list) &&
		   is_word(list[j], "private") && is_word(list[j+1], "=") &&
		   list[j+2].quote && list[j+2].text == "file" {return true}
		depth += program_depth(list[j])
	}
	return false
}

@(private)
declaration :: proc(list: []Token, i: int) -> bool {
	return is_word(list[i], ":") && (i == 0 || !is_word(list[i-1], ":"))
}

// Odin permits UTF-8 identifiers. The ASCII tokenizer can leave an ASCII
// suffix as a separate token, so reject it as an unreadable declaration.
@(private)
declaration_first :: proc(list: []Token, i: int, text: string) -> int {
	j := i-1
	for j >= 0 {
		t := list[j]
		if !identifier(t) || (t.start > 0 && text[t.start-1] >= 0x80) {return -1}
		if j < 2 || !is_word(list[j-1], ",") {return j}
		j -= 2
	}
	return -1
}

@(private)
package_alias_operand :: proc(list: []Token, i: int) -> bool {
	j := i-1
	for j >= 0 && is_word(list[j], "(") {j -= 1}
	if j < 0 {return false}
	if is_word(list[j], ",") {
		// Look past earlier values of a multi-name declaration. An unmatched
		// opener means the comma belongs to a call or literal instead.
		depth := 0
		for j -= 1; j >= 0; j -= 1 {
			t := list[j]
			if depth == 0 && (is_word(t, ":") || is_word(t, "=") || is_word(t, ";")) {break}
			depth -= program_depth(t)
			if depth < 0 {return false}
		}
	}
	return j >= 2 && is_word(list[j], ":") && is_word(list[j-1], ":") && identifier(list[j-2])
}

@(private)
import_path :: proc(list: []Token, i: int) -> (alias, path: string) {
	j := i+1
	if j < len(list) && identifier(list[j]) {
		alias = list[j].text
		j += 1
	}
	if j >= len(list) || !list[j].quote {return "", ""}
	path = list[j].text
	if alias == "" {
		start := max(strings.last_index_byte(path, '/'), strings.last_index_byte(path, ':'))+1
		alias = path[start:]
	}
	return alias, path
}

@(private)
builtin_call :: proc(word: string) -> bool {
	return has({"max", "min", "abs", "clamp", "len", "cap", "size_of", "align_of", "offset_of",
	            "transmute", "cast", "Maybe", "bool", "b8", "b16", "b32", "b64", "rune", "byte",
	            "int", "uint", "uintptr", "i8", "i16", "i32", "i64", "i128", "u8", "u16", "u32",
	            "u64", "u128", "i16le", "i32le", "i64le", "i128le", "u16le", "u32le", "u64le",
	            "u128le", "i16be", "i32be", "i64be", "i128be", "u16be", "u32be", "u64be", "u128be",
	            "f16", "f32", "f64", "f16le", "f32le", "f64le", "f16be", "f32be", "f64be",
	            "complex32", "complex64", "complex128", "quaternion64", "quaternion128", "quaternion256"}, word)
}

// lifetime: resulting words borrow text until program_file_destroy.
scan_program :: proc(path, text: string, allocator: mem.Allocator) -> (out: Program_File, err: mem.Allocator_Error) {
	list := tokens(text, .Odin, allocator) or_return
	defer delete(list)
	result: Program_File
	published := false
	defer if !published {program_file_destroy(&result, allocator)}
	names := make([dynamic]string, allocator) or_return
	defer delete(names)
	all_names := make([dynamic]string, allocator) or_return
	defer delete(all_names)
	calls := make([dynamic]Builtin_Call, allocator) or_return
	defer delete(calls)
	imports := make([dynamic]Path_Pair, allocator) or_return
	defer delete(imports)
	result.plain = make(map[string]bool, 16, allocator) or_return
	selected := make([dynamic]Selected_Name, allocator) or_return
	defer delete(selected)
	locals := local_occurrences(list[:], text, allocator) or_return
	defer delete(locals, allocator)

	depth := 0
	hidden, nested_declarations := false, false
	for t, i in list {
		if depth == 0 {
			switch {
			case is_word(t, "@"):
				hidden = hidden || file_private(list[:], i)
			case is_word(t, "when"),
			     is_word(t, "foreign") && (i+1 >= len(list) || !is_word(list[i+1], "import")):
				nested_declarations = true
				hidden = false
			case is_word(t, "import"):
				hidden = false
				alias, imported_path := import_path(list[:], i)
				if alias != "" {append(&imports, Path_Pair{alias, imported_path}) or_return}
			case declaration(list[:], i):
				if first := declaration_first(list[:], i, text); first >= 0 {
					for j := first; j < i; j += 2 {
						word := list[j].text
						append(&all_names, word) or_return
						if !hidden && word != "_" {append(&names, word) or_return}
					}
				}
				hidden = false
			}
		}
		depth += program_depth(t)
	}

	variable := ""
	depth = 0
	feature_start := -1
	for t, i in list {
		prev, next: Token
		if i > 0 {prev = list[i-1]}
		if i+1 < len(list) {next = list[i+1]}
		after_dot := is_word(prev, ".")
		if identifier(t) {
			if !after_dot && !locals[i] {
				map_insert(&result.plain, t.text, true) or_return
			} else if after_dot && i >= 2 && identifier(list[i-2]) &&
			          (i < 3 || !is_word(list[i-3], ".")) {
				for imported in imports {
					if imported.path != list[i-2].text {continue}
					member := Selected_Name{imported.value, t.text}
					if !slice.contains(selected[:], member) {append(&selected, member) or_return}
				}
			}
			if result.second == "" && imported_alias(imports[:], t.text) && !is_word(next, ".") &&
			   package_alias_operand(list[:], i) {
				result.second, result.second_word = "gives package", t.text
			}
		}
		if i >= 2 && is_word(t, "feature") && is_word(prev, "+") && is_word(list[i-2], "#") {
			feature_start = t.start
		}
		if feature_start >= 0 && result.second == "" && i+2 < len(list) &&
		   is_word(t, "using") && is_word(next, "-") && is_word(list[i+2], "stmt") &&
		   !strings.contains_any(text[feature_start:t.start], "\r\n") {
			result.second = "uses using-stmt"
		}
		if declaration(list[:], i) && nested_declarations && depth > 0 && identifier(prev) {
			if first := declaration_first(list[:], i, text); first >= 0 {
				for j := first; j < i; j += 2 {append(&names, list[j].text) or_return}
			}
		}
		if depth == 0 {
			if is_word(t, "@") || is_word(t, "import") || is_word(t, ";") {variable = ""}
			if declaration(list[:], i) {
				variable = ""
				if identifier(prev) && !is_word(next, ":") {variable = prev.text}
			}
		}

		if result.start == "" {
			switch {
			case is_word(t, "@"):
				j := i+1
				if is_word(next, "(") {j += 1}
				attr_depth := 0
				for j < len(list) {
					attr := list[j]
					if attr_depth == 0 && !attr.quote && identifier(attr) &&
					   ((j == i+1 || j == i+2) || is_word(list[j-1], ",")) &&
					   !has({"test", "private", "require_results", "rodata", "static", "thread_local",
					         "optimization_mode", "cold"}, attr.text) {
						result.start, result.word = "attribute", attr.text
						break
					}
					if !is_word(next, "(") || (attr_depth == 0 && is_word(attr, ")")) {break}
					attr_depth += program_depth(attr)
					j += 1
				}
			case is_word(t, "foreign"):
				result.start = "foreign"
			case is_word(t, "import"):
				_, imported := import_path(list[:], i)
				if strings.has_prefix(imported, "vendor:") || strings.has_prefix(imported, "shared:") {
					result.start, result.word = "import", imported
				}
			case depth == 0 && is_word(t, "when"):
				result.start = "when at file scope"
			case depth == 0 && declaration(list[:], i):
				first := declaration_first(list[:], i, text)
				if first < 0 {
					result.start = "a declaration Raven cannot read"
				} else if is_test_file(path) {
					for j := first; j < i; j += 2 {
						if is_word(list[j], "main") {result.start = "main"; break}
					}
				}
			case variable != "" && is_word(t, "("):
				if !prev.quote && has({"+", "-", "*", "/", "%", "&", "|", "~", "!", "<", "=", ",", "(", "[", "{"}, prev.text) {
					break
				}
				if identifier(prev) && builtin_call(prev.text) &&
				   (i < 2 || !is_word(list[i-2], ".")) && !contains(all_names[:], prev.text) {
					append(&calls, Builtin_Call{prev.text, variable}) or_return
				} else {
					result.start, result.word = "global", variable
				}
			}
		}
		depth += program_depth(t)
	}

	result.names = clone_strings(names[:], allocator) or_return
	result.calls = make([]Builtin_Call, len(calls), allocator) or_return
	copy(result.calls, calls[:])
	result.selected = make([]Selected_Name, len(selected), allocator) or_return
	copy(result.selected, selected[:])
	published = true
	return result, nil
}

@(private)
imported_alias :: proc(imports: []Path_Pair, name: string) -> bool {
	for imported in imports {
		if imported.path == name {return true}
	}
	return false
}

names_test_file :: proc(live, test: Program_File) -> string {
	for name in test.names {
		if live.plain[name] {return name}
	}
	return ""
}

selects_test_file :: proc(live, test: Program_File, path: string) -> string {
	for selected in live.selected {
		if selected.path == path && contains(test.names, selected.member) {return selected.member}
	}
	return ""
}

redeclared_call :: proc(file, other: Program_File) -> string {
	for call in file.calls {
		if contains(other.names, call.callee) {return call.variable}
	}
	return ""
}
