package main

// Odin wrappers for a Lean module's scalar exports. Two independent sources must agree:
// the elaborated types (the export table) and the C prototypes of Lean's backend.

import "core:fmt"
import "core:slice"
import "core:strings"

Scalar_Type :: struct {
	lean, c, abi, api, kind: string,
}

SCALAR_TYPES := [?]Scalar_Type {
	{"UInt8", "uint8_t", "u8", "u8", "unsigned"},
	{"UInt16", "uint16_t", "u16", "u16", "unsigned"},
	{"UInt32", "uint32_t", "u32", "u32", "unsigned"},
	{"UInt64", "uint64_t", "u64", "u64", "unsigned"},
	{"USize", "size_t", "uint", "uint", "unsigned"},
	{"Int8", "uint8_t", "u8", "i8", "signed"},
	{"Int16", "uint16_t", "u16", "i16", "signed"},
	{"Int32", "uint32_t", "u32", "i32", "signed"},
	{"Int64", "uint64_t", "u64", "i64", "signed"},
	{"Bool", "uint8_t", "u8", "bool", "bool"},
}

scalar_type :: proc(name: string) -> (Scalar_Type, bool) {
	for t in SCALAR_TYPES {
		if t.lean == name {return t, true}
	}
	return {}, false
}

BINDINGS_PREFIX :: "Lean ABI error: "
BINDINGS_USAGE :: "usage: bindings.py MODULE.c EXPORTS.json [ODIN_PACKAGE [LIBRARY]]"

is_lower :: proc(c: u8) -> bool {return c >= 'a' && c <= 'z'}
is_ascii_letter :: proc(c: u8) -> bool {return is_lower(c) || (c >= 'A' && c <= 'Z')}
is_ascii_digit :: proc(c: u8) -> bool {return c >= '0' && c <= '9'}
is_word_byte :: proc(c: u8) -> bool {return is_ascii_letter(c) || is_ascii_digit(c) || c == '_'}

// [a-z][a-z0-9_]*, whole text
is_package_name :: proc(s: string) -> bool {
	if len(s) == 0 || !is_lower(s[0]) {return false}
	for c in transmute([]byte)s {
		if !(is_lower(c) || is_ascii_digit(c) || c == '_') {return false}
	}
	return true
}

// [A-Za-z][A-Za-z0-9_]*, whole text
is_library_name :: proc(s: string) -> bool {
	if len(s) == 0 || !is_ascii_letter(s[0]) {return false}
	for c in transmute([]byte)s {
		if !is_word_byte(c) {return false}
	}
	return true
}

// raven_[a-z0-9_]+, whole text
is_export_name :: proc(s: string) -> bool {
	if !strings.has_prefix(s, "raven_") || len(s) == len("raven_") {return false}
	for c in transmute([]byte)s[len("raven_"):] {
		if !(is_lower(c) || is_ascii_digit(c) || c == '_') {return false}
	}
	return true
}

// Starts with raven_initialize or raven_is_initialized, then _ or the end.
is_reserved_export :: proc(s: string) -> bool {
	for stem in ([]string{"raven_initialize", "raven_is_initialized"}) {
		if strings.has_prefix(s, stem) && (len(s) == len(stem) || s[len(stem)] == '_') {return true}
	}
	return false
}

C_Prototype :: struct {
	result, name, params: string,
}

// The pattern ^LEAN_EXPORT (\S+) (raven_\w+)\(([^)]*)\);$ at top-level line starts
// outside C comments and string/char literals. `after` is the end of the match.
next_prototype :: proc(text: string, at: int) -> (proto: C_Prototype, after: int, ok: bool) {
	i := at
	n := len(text)
	for i < n {
		if i == 0 || text[i - 1] == '\n' {
			if p, end, found := prototype_at(text, i); found {return p, end, true}
		}
		c := text[i]
		if c == '/' && i + 1 < n && text[i + 1] == '*' {
			i += 2
			for i + 1 < n && !(text[i] == '*' && text[i + 1] == '/') {i += 1}
			if i + 1 < n {i += 2} else {i = n}
			continue
		}
		if c == '/' && i + 1 < n && text[i + 1] == '/' {
			next := strings.index_byte(text[i:], '\n')
			if next < 0 {break}
			i += next + 1
			continue
		}
		if c == '"' || c == '\'' {
			quote := c
			i += 1
			for i < n {
				if text[i] == '\\' && i + 1 < n {
					i += 2
					continue
				}
				if text[i] == quote {
					i += 1
					break
				}
				i += 1
			}
			continue
		}
		i += 1
	}
	return {}, n, false
}

prototype_at :: proc(text: string, at: int) -> (proto: C_Prototype, after: int, ok: bool) {
	HEAD :: "LEAN_EXPORT "
	if !strings.has_prefix(text[at:], HEAD) {return}
	result_start := at + len(HEAD)
	// ASCII mode: \S excludes only the ASCII spaces.
	result_end := result_start
	for result_end < len(text) && !is_ascii_space(text[result_end]) {result_end += 1}
	if result_end == result_start || result_end >= len(text) || text[result_end] != ' ' {return}
	name_start := result_end + 1
	if !strings.has_prefix(text[name_start:], "raven_") {return}
	name_end := name_start + len("raven_")
	for name_end < len(text) && is_word_byte(text[name_end]) {name_end += 1}
	if name_end == name_start + len("raven_") || name_end >= len(text) || text[name_end] != '(' {return}
	close := strings.index_byte(text[name_end + 1:], ')')
	if close < 0 {return}
	close += name_end + 1
	if close + 1 >= len(text) || text[close + 1] != ';' {return}
	end := close + 2
	if end < len(text) && text[end] != '\n' {return}
	return C_Prototype{text[result_start:result_end], text[name_start:name_end], text[name_end + 1:close]}, end, true
}

is_ascii_space :: proc(c: u8) -> bool {
	return c == ' ' || (c >= '\t' && c <= '\r')
}

C_Signature :: struct {
	result: string,
	params: []string,
}

Lean_Export :: struct {
	name, lean, result: string,
	params:             []string,
}

parse_exports :: proc(exports: Json_Data) -> (items: []Lean_Export, names: map[string]bool, err: string, ok: bool) {
	prefixed :: proc(format: string, args: ..any) -> string {
		return strings.concatenate({BINDINGS_PREFIX, fmt.aprintf(format, ..args)})
	}
	supported := "UInt8, UInt16, UInt32, UInt64, USize, Int8, Int16, Int32, Int64, Bool"
	unsupported :: proc(name, supported: string) -> string {
		return strings.concatenate({BINDINGS_PREFIX, "unsupported Lean type '", name, "' (supported: ", supported, ")"})
	}
	list, is_list := exports.(Json_List)
	if !is_list || len(list) == 0 {
		return nil, nil, prefixed("module has no @[export] declarations"), false
	}
	items = make([]Lean_Export, len(list))
	names = make(map[string]bool)
	for entry, index in list {
		malformed := prefixed("export table entry %d is malformed", index)
		dict, is_dict := entry.(Json_Dict)
		if !is_dict {return nil, nil, malformed, false}
		e := &items[index]
		name_value, has_name := json_get(dict, "export")
		name, name_ok := name_value.(string)
		if !has_name || !name_ok {return nil, nil, malformed, false}
		e.name = name
		if !is_export_name(name) {
			return nil, nil, prefixed("export name '%s' must match raven_[a-z0-9_]+", name), false
		}
		if is_reserved_export(name) {
			return nil, nil, prefixed("export name '%s' is reserved", name), false
		}
		if name in names {
			return nil, nil, prefixed("duplicate export name '%s'", name), false
		}
		names[name] = true
		params_value, has_params := json_get(dict, "params")
		params, params_ok := params_value.(Json_List)
		if !has_params || !params_ok {return nil, nil, malformed, false}
		lean_value, has_lean := json_get(dict, "lean")
		lean, lean_ok := json_scalar_text(lean_value)
		if !has_lean || !lean_ok {return nil, nil, malformed, false}
		e.lean = lean
		if len(params) == 0 {
			return nil, nil, prefixed("%s (%s) has no parameters; exports must be functions", name, lean), false
		}
		result_value, has_result := json_get(dict, "result")
		if !has_result {return nil, nil, malformed, false}
		e.params = make([]string, len(params))
		for i in 0 ..= len(params) {
			value := params[i] if i < len(params) else result_value
			p, p_ok := value.(string)
			if !p_ok {return nil, nil, malformed, false}
			if strings.has_prefix(p, "?") {
				return nil, nil, prefixed("%s (%s) uses a non-scalar type '%s'", name, lean, p[1:]), false
			}
			if _, known := scalar_type(p); !known {return nil, nil, unsupported(p, supported), false}
			if i < len(params) {e.params[i] = p} else {e.result = p}
		}
	}
	return items, names, "", true
}

// Pure. The former bindings.py after its argument checks.
bindings_render :: proc(
	c_text: string,
	exports: Json_Data,
	c_name, exports_name, pkg, library: string,
) -> (
	text, err: string,
	ok: bool,
) {
	items, names, parse_err, parse_ok := parse_exports(exports)
	if !parse_ok {return "", parse_err, false}
	return bindings_render_parsed(c_text, items, names, c_name, exports_name, pkg, library)
}

bindings_render_parsed :: proc(
	c_text: string,
	items: []Lean_Export,
	names: map[string]bool,
	c_name, exports_name, pkg, library: string,
) -> (
	text, err: string,
	ok: bool,
) {
	prefixed :: proc(format: string, args: ..any) -> string {
		return strings.concatenate({BINDINGS_PREFIX, fmt.aprintf(format, ..args)})
	}

	// Second source: the C prototypes.
	prototypes := make(map[string]C_Signature)
	order := make([dynamic]string)
	for at := 0; at < len(c_text); {
		proto, after, found := next_prototype(c_text, at)
		if !found {break}
		at = after
		if proto.name in prototypes {
			return "", prefixed("duplicate C prototype for %s", proto.name), false
		}
		params: []string
		if proto.params != "" && proto.params != "void" {
			parts := strings.split(proto.params, ",")
			for &part in parts {part = strip_unicode(part)}
			params = parts
		}
		prototypes[proto.name] = C_Signature{proto.result, params}
		append(&order, proto.name)
	}
	// N4: the first in the order of the export table.
	for e in items {
		if e.name not_in prototypes {
			return "", prefixed("Lean exports %s but %s has no LEAN_EXPORT prototype for it", e.name, c_name), false
		}
	}
	for name in order {
		if name not_in names {
			return "", prefixed("%s exports %s but Lean reports no such @[export]", c_name, name), false
		}
	}

	source := exports_name[strings.last_index_byte(exports_name, '/') + 1:]
	lines := strings.builder_make()
	fmt.sbprintf(&lines, "// Generated by raven-lean bindings from %s and the Lean C output. DO NOT EDIT.\n", source)
	strings.write_string(&lines, "// Lean types are checked against both the elaborated signature and the C prototype.\n")
	strings.write_string(&lines, "package ")
	strings.write_string(&lines, pkg)
	strings.write_string(&lines, "\n\nimport \"core:fmt\"\n\n")
	strings.write_string(&lines, strings.concatenate({"foreign import verified \"system:", library, "\"\nforeign verified {\n"}))
	strings.write_string(&lines, strings.concatenate({"    @(link_name = \"raven_initialize_", library, "\") raven_initialize :: proc \"c\" () -> i32 ---\n"}))
	strings.write_string(&lines, strings.concatenate({"    @(link_name = \"raven_is_initialized_", library, "\") raven_is_initialized :: proc \"c\" () -> i32 ---\n"}))
	wrappers := strings.builder_make()
	strings.write_string(&wrappers, "\n@(private)\nrequire_initialized :: proc(name: string) {\n    if raven_is_initialized() != 1 {\n        fmt.panicf(\"lean-odin: %s called before a successful raven_initialize()\", name)\n    }\n}\n")

	slice.sort_by(items, proc(a, b: Lean_Export) -> bool {return a.name < b.name})
	for e in items {
		proto := prototypes[e.name]
		where_text := strings.concatenate({e.name, " (", e.lean, ")"})
		if len(proto.params) != len(e.params) {
			return "", prefixed("%s: Lean has %d parameters, C prototype has %d", where_text, len(e.params), len(proto.params)), false
		}
		for p, i in e.params {
			t, _ := scalar_type(p)
			if proto.params[i] != t.c {
				return "", prefixed("%s: parameter %d is Lean %s (C %s) but the C prototype says %s", where_text, i, p, t.c, proto.params[i]), false
			}
		}
		r, _ := scalar_type(e.result)
		if proto.result != r.c {
			return "", prefixed("%s: result is Lean %s (C %s) but the C prototype says %s", where_text, e.result, r.c, proto.result), false
		}

		abi := strings.builder_make()
		api := strings.builder_make()
		args := strings.builder_make()
		for p, i in e.params {
			t, _ := scalar_type(p)
			if i > 0 {
				strings.write_string(&abi, ", ")
				strings.write_string(&api, ", ")
				strings.write_string(&args, ", ")
			}
			fmt.sbprintf(&abi, "a%d: %s", i, t.abi)
			fmt.sbprintf(&api, "a%d: %s", i, t.api)
			switch t.kind {
			case "signed":
				fmt.sbprintf(&args, "transmute(%s)a%d", t.abi, i)
			case "bool":
				fmt.sbprintf(&args, "u8(1) if a%d else u8(0)", i)
			case:
				fmt.sbprintf(&args, "a%d", i)
			}
		}
		strings.write_string(&lines, strings.concatenate({"    @(private, link_name = \"", e.name, "\") c_", e.name, " :: proc \"c\" (", strings.to_string(abi), ") -> ", r.abi, " ---\n"}))

		w := &wrappers
		strings.write_string(w, "\n// Lean: ")
		strings.write_string(w, e.lean)
		strings.write_string(w, " : ")
		strings.write_string(w, strings.join(e.params, " -> "))
		strings.write_string(w, strings.concatenate({" -> ", e.result, "\n"}))
		strings.write_string(w, strings.concatenate({e.name, " :: proc(", strings.to_string(api), ") -> ", r.api, " {\n"}))
		strings.write_string(w, strings.concatenate({"    require_initialized(\"", e.name, "\")\n"}))
		strings.write_string(w, strings.concatenate({"    r := c_", e.name, "(", strings.to_string(args), ")\n"}))
		switch r.kind {
		case "signed":
			strings.write_string(w, strings.concatenate({"    return transmute(", r.api, ")r\n"}))
		case "bool":
			strings.write_string(w, strings.concatenate({"    if r > 1 { fmt.panicf(\"lean-odin: ", e.name, " returned %d, which is not a Lean Bool\", r) }\n"}))
			strings.write_string(w, "    return r == 1\n")
		case:
			strings.write_string(w, "    return r\n")
		}
		strings.write_string(w, "}\n")
	}
	strings.write_string(&lines, "}\n")
	text = strings.concatenate({strings.to_string(lines), strings.to_string(wrappers)})
	if encoding := encode_error(text); encoding.kind != "" {
		return "", strings.concatenate({encoding.kind, ": ", encoding.message}), false
	}
	return text, "", true
}

// The export table and the C file are text files: decoded strictly, newlines translated.
read_text_file :: proc(path: string) -> (text: string, err: Text_Error) {
	data, read_err := read_file(path)
	if read_err.kind != "" {return "", read_err}
	decoded, decode_err := decode_utf8_strict(data)
	if decode_err.kind != "" {return "", decode_err}
	return universal_newlines(decoded), {}
}

// Renders the bindings of the arguments of the former bindings.py.
bindings_text :: proc(args: []string) -> (text: string, code: int) {
	if len(args) < 2 {
		write_stderr(BINDINGS_USAGE + "\n")
		return "", EXIT_USAGE
	}
	c_file, exports_file := args[0], args[1]
	pkg := args[2] if len(args) > 2 else "lean_odin"
	library := args[3] if len(args) > 3 else "raven"
	if !is_package_name(pkg) || !is_library_name(library) {
		write_stderr("Invalid Odin package or library name\n")
		return "", EXIT_USAGE
	}
	exports_text, exports_err := read_text_file(exports_file)
	if exports_err.kind != "" {return "", report_uncaught(exports_err)}
	exports, json_err := json_loads(exports_text)
	if json_err.kind != "" {return "", report_uncaught(json_err)}
	// The export table is validated once before the C file is read.
	items, names, parse_err, parse_ok := parse_exports(exports)
	if !parse_ok {
		write_stderr(strings.concatenate({parse_err, "\n"}))
		return "", EXIT_FAILURE
	}
	c_text, c_err := read_text_file(c_file)
	if c_err.kind != "" {return "", report_uncaught(c_err)}
	rendered, message, ok := bindings_render_parsed(c_text, items, names, c_file, exports_file, pkg, library)
	if !ok {
		write_stderr(strings.concatenate({message, "\n"}))
		return "", EXIT_FAILURE
	}
	return rendered, 0
}
