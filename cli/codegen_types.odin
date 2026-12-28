package main

// The type registry of the generator: one Odin declaration and decoder per Quint type.

import "core:fmt"
import "core:slice"
import "core:strings"

CODEGEN_MAX_DEPTH :: 400

ODIN_KEYWORDS := [?]string {
	"import", "foreign", "package", "typeid", "when", "where", "if", "else", "for", "switch", "in", "not_in", "do",
	"case", "break", "continue", "fallthrough", "defer", "return", "proc", "struct", "union", "enum", "bit_set",
	"bit_field", "map", "dynamic", "auto_cast", "cast", "transmute", "distinct", "using", "context", "or_else",
	"or_return", "or_break", "or_continue", "asm", "matrix", "nil", "true", "false",
}

INT_TYPE_NAMES := [?]string{"i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64", "int", "uint"}

// [A-Za-z_][A-Za-z0-9_]*, whole text
is_identifier :: proc(s: string) -> bool {
	if len(s) == 0 || !(is_ascii_letter(s[0]) || s[0] == '_') {return false}
	for c in transmute([]byte)s {
		if !is_word_byte(c) {return false}
	}
	return true
}

// Rec_ or Tuple_ and one or more ASCII digits
is_reserved_type :: proc(s: string) -> bool {
	for stem in ([]string{"Rec_", "Tuple_"}) {
		if !strings.has_prefix(s, stem) || len(s) == len(stem) {continue}
		all := true
		for c in transmute([]byte)s[len(stem):] {
			if !is_ascii_digit(c) {all = false}
		}
		if all {return true}
	}
	return false
}

Type_Info :: struct {
	otype, dec: string,
}

Int_Types :: struct {
	entries:  Json_Dict,
	fallback: Json_Data,
}

Key_Cache_Key :: struct {
	ptr:    rawptr,
	length: int,
	scope:  string,
}

// lifetime: every pointer and map lives in the command arena.
Generator :: struct {
	err:         string, // the complete message; "" while generation succeeds
	action:      Json_Data,
	int_types:   Int_Types,
	typedefs:    map[string]Json_Data,
	decls:       map[string]string,
	decoders:    map[string]string,
	memo:        map[string]Type_Info,
	key_cache:   map[Key_Cache_Key]string,
	in_progress: map[string]bool,
	used_paths:  map[string]bool,
	uses_entry:  bool,
	counter:     int,
	scope:       string,
	depth:       int,
}

// Records the first failure.
die :: proc(g: ^Generator, parts: ..string) -> bool {
	if g.err == "" {
		g.err = strings.concatenate({"codegen: ", strings.concatenate(parts)})
	}
	return false
}

// N2: well formed JSON with the wrong shape.
wrong_shape :: proc(g: ^Generator, what: string) -> bool {
	return die(g, "unexpected shape of ", what)
}

// d.get(key) on a dict.
dict_get :: proc(g: ^Generator, value: Json_Data, key, what: string) -> (item: Json_Data, found, ok: bool) {
	dict, is_dict := value.(Json_Dict)
	if !is_dict {
		wrong_shape(g, what)
		return nil, false, false
	}
	item, found = json_get(dict, key)
	return item, found, true
}

// d[key]
dict_need :: proc(g: ^Generator, value: Json_Data, key, what: string) -> (item: Json_Data, ok: bool) {
	found: bool
	item, found = dict_get(g, value, key, what) or_return
	if !found {return nil, wrong_shape(g, what)}
	return item, true
}

need_string :: proc(g: ^Generator, value: Json_Data, key, what: string) -> (text: string, ok: bool) {
	item := dict_need(g, value, key, what) or_return
	s, is_string := item.(string)
	if !is_string {return "", wrong_shape(g, what)}
	return s, true
}

// The text of an f-string placeholder.
text_of :: proc(g: ^Generator, value: Json_Data, what: string) -> (text: string, ok: bool) {
	s, scalar := json_scalar_text(value)
	if !scalar {return "", wrong_shape(g, what)}
	return s, true
}

kind_of :: proc(g: ^Generator, t: Json_Data) -> (kind: string, ok: bool) {
	value, found := dict_get(g, t, "kind", "a type") or_return
	if !found {return "", true}
	s, is_string := value.(string)
	if !is_string {return text_of(g, value, "a type kind")}
	return s, true
}

ident :: proc(g: ^Generator, name: Json_Data, place: string) -> (text: string, ok: bool) {
	s, is_string := name.(string)
	if !is_string || !is_identifier(s) {
		shown := text_of(g, name, "a name") or_return
		return "", die(g, place, ": \"", shown, "\" is not a valid Odin identifier")
	}
	for keyword in ODIN_KEYWORDS {
		if s == keyword {
			return "", die(g, place, ": \"", s, "\" is an Odin keyword; rename it in the Quint spec")
		}
	}
	return s, true
}

decl_set :: proc(g: ^Generator, name, text: string) -> bool {
	if name in g.decls {
		return die(g, "generated type name \"", name, "\" is declared twice (name collision, e.g. a sum variant type vs a user type)")
	}
	g.decls[name] = text
	return true
}

next_counter :: proc(g: ^Generator) -> int {
	n := g.counter
	g.counter += 1
	return n
}

int_type :: proc(g: ^Generator, path: string) -> (name: string, ok: bool) {
	g.used_paths[path] = true
	value, found := json_get(g.int_types.entries, path)
	if !found || !json_truthy(value) {value = g.int_types.fallback}
	s, is_string := value.(string)
	if is_string {
		for t in INT_TYPE_NAMES {
			if s == t {return t, true}
		}
	}
	shown := text_of(g, value, "int_types") or_return
	return "", die(g, "int_types[", path, "] = ", shown, " is not a supported Odin integer type")
}

prim :: proc(g: ^Generator, otype, fn, body: string) -> Type_Info {
	if fn not_in g.decoders {
		g.decoders[fn] = strings.concatenate({fn, " :: proc(v: q.Value, a: mem.Allocator) -> (", otype, ", q.Decode_Error) {\n    ", body, "\n}"})
	}
	return Type_Info{otype, fn}
}

// The field list of a closed row. fieldName and fieldType are read by the callers.
row_fields :: proc(g: ^Generator, t: Json_Data, path: string) -> (items: Json_List, ok: bool) {
	fields, found := dict_get(g, t, "fields", "a row type") or_return
	if !found || !json_truthy(fields) {return nil, die(g, path, ": unexpected row shape")}
	kind, kind_found := dict_get(g, fields, "kind", "a row") or_return
	if s, is_string := kind.(string); !kind_found || !is_string || s != "row" {
		return nil, die(g, path, ": unexpected row shape")
	}
	other, _ := dict_get(g, fields, "other", "a row") or_return
	if json_truthy(other) {
		other_kind, _ := dict_get(g, other, "kind", "a row") or_return
		if s, is_string := other_kind.(string); !is_string || s != "empty" {
			return nil, die(g, path, ": open (polymorphic) record rows are unsupported")
		}
	}
	list := dict_need(g, fields, "fields", "a row") or_return
	items_list, is_list := list.(Json_List)
	if !is_list {return nil, wrong_shape(g, "a row")}
	return items_list, true
}

field_name :: proc(g: ^Generator, f: Json_Data) -> (value: Json_Data, text: string, ok: bool) {
	value = dict_need(g, f, "fieldName", "a field") or_return
	text = text_of(g, value, "a field name") or_return
	return value, text, true
}

field_type :: proc(g: ^Generator, f: Json_Data) -> (Json_Data, bool) {
	return dict_need(g, f, "fieldType", "a field")
}

enter_type :: proc(g: ^Generator, path: string) -> bool {
	g.depth += 1
	if g.depth <= CODEGEN_MAX_DEPTH {return true}
	return die(g, path, ": Quint type nested deeper than 400")
}

// Inside a type imported as q::T, unqualified names resolve to q::<name> when present.
resolve_const_name :: proc(g: ^Generator, name: string) -> string {
	if !strings.contains(name, "::") && g.scope != "" {
		scoped := strings.concatenate({g.scope, name})
		if scoped in g.typedefs {return scoped}
	}
	return name
}

// The structural key of a type. It can report a row error itself.
key_of :: proc(g: ^Generator, t: Json_Data) -> (key: string, ok: bool) {
	enter_type(g, "type") or_return
	defer g.depth -= 1
	cache_key: Key_Cache_Key
	cacheable := false
	if dict, is_dict := t.(Json_Dict); is_dict && len(dict) > 0 {
		cache_key = Key_Cache_Key{raw_data(dict), len(dict), g.scope}
		cacheable = true
		if cached, found := g.key_cache[cache_key]; found {return cached, true}
	}
	kind := kind_of(g, t) or_return
	switch kind {
	case "int", "bool", "str":
		key = kind
	case "const":
		name := dict_need(g, t, "name", "a type") or_return
		text := text_of(g, name, "a type name") or_return
		key = strings.concatenate({"const:", resolve_const_name(g, text)})
	case "set", "list":
		elem := dict_need(g, t, "elem", "a type") or_return
		inner := key_of(g, elem) or_return
		key = strings.concatenate({kind, "(", inner, ")"})
	case "fun":
		arg := dict_need(g, t, "arg", "a type") or_return
		arg_key := key_of(g, arg) or_return
		res := dict_need(g, t, "res", "a type") or_return
		res_key := key_of(g, res) or_return
		key = strings.concatenate({"fun(", arg_key, ",", res_key, ")"})
	case "tup", "rec":
		fields := row_fields(g, t, "tuple" if kind == "tup" else "record") or_return
		parts := make([]string, len(fields))
		for f, i in fields {
			if kind == "tup" {
				inner := field_type(g, f) or_return
				parts[i] = key_of(g, inner) or_return
			} else {
				_, text := field_name(g, f) or_return
				inner := field_type(g, f) or_return
				inner_key := key_of(g, inner) or_return
				parts[i] = strings.concatenate({text, ":", inner_key})
			}
		}
		key = strings.concatenate({kind, "(", strings.join(parts, ","), ")"})
	case:
		key = strings.concatenate({"?", kind})
	}
	if cacheable {g.key_cache[cache_key] = key}
	return key, true
}

Struct_Field :: struct {
	fname: string,
	key:   Json_Data,
	info:  Type_Info,
}

field_block :: proc(out: ^strings.Builder, f: Struct_Field, source: string) {
	quoted := json_dumps(f.key)
	strings.write_string(out, strings.concatenate({
		"    {\n        x, e := ", f.info.dec, "(", source, ", a)\n",
		"        if e != nil { return r, q.in_field(e, ", quoted, ") }\n",
		"        r.", f.fname, " = x\n    }",
	}))
}

struct_decl :: proc(g: ^Generator, name: string, fields: Json_List, path: string, tuple_like: bool) -> (result: Type_Info, ok: bool) {
	infos := make([]Struct_Field, len(fields))
	for f, i in fields {
		key, text := field_name(g, f) or_return
		fname: string
		if tuple_like {
			fname = strings.concatenate({"f", text})
		} else {
			fname = ident(g, key, path) or_return
		}
		inner := field_type(g, f) or_return
		child := info(g, inner, strings.concatenate({path, ".", text})) or_return
		infos[i] = Struct_Field{fname, key, child}
	}
	body := strings.builder_make()
	for f, i in infos {
		if i > 0 {strings.write_byte(&body, '\n')}
		strings.write_string(&body, strings.concatenate({"    ", f.fname, ": ", f.info.otype, ","}))
	}
	decl_set(g, name, strings.concatenate({name, " :: struct {\n", strings.to_string(body), "\n}"})) or_return
	out := strings.builder_make()
	strings.write_string(&out, strings.concatenate({"decode_", name, " :: proc(v: q.Value, a: mem.Allocator) -> (r: ", name, ", err: q.Decode_Error) {\n"}))
	if tuple_like {
		strings.write_string(&out, fmt.aprintf("    t := q.expect_tuple(v, %d) or_return", len(infos)))
	} else {
		keys := make([]string, len(infos))
		for f, i in infos {keys[i] = json_dumps(f.key)}
		strings.write_string(&out, "    rec := q.expect_record(v) or_return\n")
		strings.write_string(&out, strings.concatenate({"    q.require_exact_fields(rec, {", strings.join(keys, ", "), "}) or_return"}))
	}
	for f, i in infos {
		strings.write_byte(&out, '\n')
		source: string
		if tuple_like {
			source = fmt.aprintf("t[%d]", i)
		} else {
			source = strings.concatenate({"q.field_value(rec, ", json_dumps(f.key), ")"})
		}
		field_block(&out, f, source)
	}
	strings.write_string(&out, "\n    return\n}")
	decoder := strings.concatenate({"decode_", name})
	g.decoders[decoder] = strings.to_string(out)
	return Type_Info{name, decoder}, true
}

info :: proc(g: ^Generator, t: Json_Data, path: string) -> (result: Type_Info, ok: bool) {
	enter_type(g, path) or_return
	defer g.depth -= 1
	kind := kind_of(g, t) or_return
	switch kind {
	case "int":
		otype := int_type(g, path) or_return
		return prim(g, otype, strings.concatenate({"decode_", otype}), strings.concatenate({"return q.expect_int(v, ", otype, ")"})), true
	case "bool":
		return prim(g, "bool", "decode_bool", "return q.expect_bool(v)"), true
	case "str":
		return prim(g, "string", "decode_string", "return q.expect_string(v)"), true
	case "const":
		name := need_string(g, t, "name", "a type name") or_return
		full := resolve_const_name(g, name)
		definition, found := g.typedefs[full]
		if !found || !json_truthy(definition) {return {}, die(g, path, ": unknown type ", name)}
		return named(g, full, definition)
	case "set", "list":
		structure := key_of(g, t) or_return
		key := strings.concatenate({structure, "@", path}) // int widths may differ by path
		if cached, found := g.memo[key]; found {return cached, true}
		elem := dict_need(g, t, "elem", "a type") or_return
		element := info(g, elem, strings.concatenate({path, "[]"})) or_return
		fn := fmt.aprintf("decode_%s_%d", kind, next_counter(g))
		res := Type_Info{strings.concatenate({"[]", element.otype}), fn}
		g.memo[key] = res
		g.decoders[fn] = strings.concatenate({
			fn, " :: proc(v: q.Value, a: mem.Allocator) -> (r: []", element.otype, ", err: q.Decode_Error) {\n",
			"    items := q.expect_", kind, "(v) or_return\n",
			"    out := q.alloc_slice(", element.otype, ", len(items), a) or_return\n",
			"    for item, i in items {\n",
			"        x, e := ", element.dec, "(item, a)\n",
			"        if e != nil { return nil, q.in_index(e, i) }\n",
			"        out[i] = x\n",
			"    }\n",
			"    return out, nil\n",
			"}",
		})
		return res, true
	case "fun":
		structure := key_of(g, t) or_return
		key := strings.concatenate({structure, "@", path})
		if cached, found := g.memo[key]; found {return cached, true}
		arg := dict_need(g, t, "arg", "a type") or_return
		k := info(g, arg, strings.concatenate({path, ".key"})) or_return
		res_type := dict_need(g, t, "res", "a type") or_return
		value := info(g, res_type, strings.concatenate({path, ".value"})) or_return
		g.uses_entry = true
		entry := strings.concatenate({"q.Entry(", k.otype, ", ", value.otype, ")"})
		fn := fmt.aprintf("decode_map_%d", next_counter(g))
		res := Type_Info{strings.concatenate({"[]", entry}), fn}
		g.memo[key] = res
		g.decoders[fn] = strings.concatenate({
			fn, " :: proc(v: q.Value, a: mem.Allocator) -> (r: []", entry, ", err: q.Decode_Error) {\n",
			"    m := q.expect_map(v) or_return\n",
			"    out := q.alloc_slice(", entry, ", len(m), a) or_return\n",
			"    for entry, i in m {\n",
			"        key, ke := ", k.dec, "(entry.key, a)\n",
			"        if ke != nil { return nil, q.in_field(q.in_index(ke, i), \"key\") }\n",
			"        value, ve := ", value.dec, "(entry.value, a)\n",
			"        if ve != nil { return nil, q.in_index(ve, i) }\n",
			"        out[i] = ", entry, "{key, value}\n",
			"    }\n",
			"    return out, nil\n",
			"}",
		})
		return res, true
	case "tup", "rec":
		structure := key_of(g, t) or_return
		key := strings.concatenate({structure, "@", path})
		if cached, found := g.memo[key]; found {return cached, true}
		tuple_like := kind == "tup"
		name := fmt.aprintf("%s_%d", "Tuple" if tuple_like else "Rec", next_counter(g))
		fields := row_fields(g, t, path) or_return
		res := struct_decl(g, name, fields, path, tuple_like) or_return
		g.memo[key] = res
		return res, true
	case "var":
		name, _ := dict_get(g, t, "name", "a type") or_return
		shown := text_of(g, name, "a type name") or_return
		return {}, die(g, path, ": polymorphic type variable '", shown, "' is unsupported")
	case "oper":
		return {}, die(g, path, ": operator types cannot appear in state or actions")
	case "sum":
		return {}, die(g, path, ": anonymous sum types are unsupported; declare a named type")
	}
	shown := kind
	if value, found := dict_get(g, t, "kind", "a type") or_return; !found || value == nil {
		shown = "None"
	}
	return {}, die(g, path, ": unsupported Quint type kind '", shown, "'")
}

named :: proc(g: ^Generator, full: string, definition: Json_Data) -> (result: Type_Info, ok: bool) {
	memo_key := strings.concatenate({"named:", full})
	if cached, found := g.memo[memo_key]; found {return cached, true}
	if g.in_progress[full] {return {}, die(g, "recursive type ", full, " is unsupported")}
	g.in_progress[full] = true
	split := strings.last_index(full, "::")
	name := full if split < 0 else full[split + 2:] // Odin type name
	saved_scope := g.scope
	g.scope = "" if split < 0 else full[:split + 2]
	ident(g, Json_Data(name), "type name") or_return
	// Synthesized names and the generated Expected type must not collide with user types.
	if action, is_dict := g.action.(Json_Dict); name == "Action" && is_dict {
		if _, has_vars := json_get(action, "vars"); has_vars {
			return {}, die(g, "type name \"Action\" collides with the generated multi-variable Action record")
		}
	}
	if is_reserved_type(name) || name == "Expected" {
		return {}, die(g, "type name \"", name, "\" is reserved for generated types (collision with synthesized Rec_N/Tuple_N/Expected names); rename it in the Quint spec")
	}
	kind := kind_of(g, definition) or_return
	res: Type_Info
	switch kind {
	case "rec", "tup":
		fields := row_fields(g, definition, name) or_return
		res = struct_decl(g, name, fields, name, kind == "tup") or_return
	case "sum":
		res = sum_decl(g, name, definition) or_return
	case:
		res = info(g, definition, name) or_return // transparent alias
	}
	g.scope = saved_scope
	g.in_progress[full] = false
	g.memo[memo_key] = res
	return res, true
}

sum_decl :: proc(g: ^Generator, name: string, definition: Json_Data) -> (result: Type_Info, ok: bool) {
	variants := row_fields(g, definition, name) or_return
	tags := make([]string, len(variants))
	for v, i in variants {
		value, _ := field_name(g, v) or_return
		tags[i] = json_dumps(value)
	}
	members := make([]string, len(variants))
	cases := make([]string, len(variants))
	for v, i in variants {
		value, _ := field_name(g, v) or_return
		label := ident(g, value, name) or_return
		variant := strings.concatenate({name, "_", label})
		members[i] = variant
		ft := field_type(g, v) or_return
		fn_json := json_dumps(value)
		kind := kind_of(g, ft) or_return
		unit := false
		if kind == "tup" {
			fields := row_fields(g, ft, variant) or_return
			unit = len(fields) == 0
		}
		head := fmt.aprintf("    case %d:\n", i)
		if unit {
			decl_set(g, variant, strings.concatenate({variant, " :: struct {}"})) or_return
			cases[i] = strings.concatenate({head, "        if e := q.expect_unit(payload); e != nil { return nil, q.in_field(e, ", fn_json, ") }\n        return ", variant, "{}, nil"})
		} else if kind == "rec" {
			fields := row_fields(g, ft, variant) or_return
			r := struct_decl(g, variant, fields, variant, false) or_return
			cases[i] = strings.concatenate({head, "        x, e := ", r.dec, "(payload, a)\n        if e != nil { return nil, q.in_field(e, ", fn_json, ") }\n        return x, nil"})
		} else {
			inner := info(g, ft, strings.concatenate({variant, ".value"})) or_return
			decl_set(g, variant, strings.concatenate({variant, " :: struct {\n    value: ", inner.otype, ",\n}"})) or_return
			cases[i] = strings.concatenate({head, "        x, e := ", inner.dec, "(payload, a)\n        if e != nil { return nil, q.in_field(e, ", fn_json, ") }\n        return ", variant, "{value = x}, nil"})
		}
	}
	lines := make([]string, len(members))
	for m, i in members {lines[i] = strings.concatenate({"    ", m, ","})}
	decl_set(g, name, strings.concatenate({name, " :: union {\n", strings.join(lines, "\n"), "\n}"})) or_return
	decoder := strings.concatenate({"decode_", name})
	g.decoders[decoder] = strings.concatenate({
		"decode_", name, " :: proc(v: q.Value, a: mem.Allocator) -> (", name, ", q.Decode_Error) {\n",
		"    idx, payload, err := q.decode_variant(v, {", strings.join(tags, ", "), "})\n",
		"    if err != nil { return nil, err }\n",
		"    switch idx {\n",
		strings.join(cases, "\n"),
		"\n    }\n    return nil, q.Decode_Fault{.Type_Mismatch, \"unreachable variant index\", 0}\n}",
	})
	return Type_Info{name, decoder}, true
}

// Approximation of ICU root collation for [A-Za-z0-9_] names: '_' < digits < letters
// (case-insensitive); ties broken lowercase-first.
locale_less :: proc(a, b: string) -> bool {
	class :: proc(c: u8) -> (int, u8) {
		switch {
		case c == '_':
			return 0, c
		case is_ascii_digit(c):
			return 1, c
		case is_ascii_letter(c):
			return 2, c | 0x20
		}
		return 3, c
	}
	for i in 0 ..< min(len(a), len(b)) {
		ac, av := class(a[i])
		bc, bv := class(b[i])
		if ac != bc {return ac < bc}
		if av != bv {return av < bv}
	}
	if len(a) != len(b) {return len(a) < len(b)}
	for i in 0 ..< len(a) {
		au := a[i] >= 'A' && a[i] <= 'Z'
		bu := b[i] >= 'A' && b[i] <= 'Z'
		if au != bu {return bu}
	}
	return false
}

sorted_values :: proc(table: map[string]string) -> []string {
	keys := make([]string, len(table))
	i := 0
	for key in table {
		keys[i] = key
		i += 1
	}
	slice.sort_by(keys, locale_less)
	values := make([]string, len(keys))
	for key, index in keys {values[index] = table[key]}
	return values
}
