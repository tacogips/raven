package main

// Schema-driven Odin code generator for Quint models. The schema comes from
// `quint typecheck --out`, Quint's own typechecked IR; unsupported constructs fail
// closed.
//
// Manifest (JSON, next to the generated files):
//   spec      path to the .qnt file, relative to the working directory
//   package   Odin package name for the generated files
//   prefix    file prefix, e.g. "kv_lease"
//   module    Quint module name (optional when the spec has one module)
//   action    {"var": "last"} or {"vars": ["op", "amount"]}
//   int_types optional {"<Type.field | var>": "i32", ..., "default": "i64"}

import "core:crypto/sha2"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"

Manifest :: struct {
	value:                          Json_Data,
	spec, package_name, prefix, path: string,
}

Codegen_Input :: struct {
	manifest:       Manifest,
	manifest_bytes: []byte,
	spec_bytes:     []byte,
	ir:             Json_Data,
}

// posixpath.normpath
normalize_path :: proc(path: string) -> string {
	if path == "" {return "."}
	slashes := 0
	if strings.has_prefix(path, "/") {
		slashes = 2 if strings.has_prefix(path, "//") && !strings.has_prefix(path, "///") else 1
	}
	parts := make([dynamic]string)
	for part in strings.split(path, "/") {
		if part == "" || part == "." {continue}
		if part != ".." || (slashes == 0 && len(parts) == 0) || (len(parts) > 0 && parts[len(parts) - 1] == "..") {
			append(&parts, part)
		} else if len(parts) > 0 {
			pop(&parts)
		}
	}
	joined := strings.join(parts[:], "/")
	result := strings.concatenate({strings.repeat("/", slashes), joined})
	return result if result != "" else "."
}

// posixpath.abspath
absolute_normal :: proc(path, cwd: string) -> string {
	if strings.has_prefix(path, "/") {return normalize_path(path)}
	return normalize_path(join_path(cwd, path) if path != "" else cwd)
}

// posixpath.relpath
relative_path :: proc(path, start, cwd: string) -> string {
	components :: proc(p: string) -> []string {
		out := make([dynamic]string)
		for part in strings.split(p, "/") {
			if part != "" {append(&out, part)}
		}
		return out[:]
	}
	from := components(absolute_normal(start, cwd))
	to := components(absolute_normal(path, cwd))
	common := 0
	for common < min(len(from), len(to)) && from[common] == to[common] {common += 1}
	parts := make([dynamic]string)
	for _ in common ..< len(from) {append(&parts, "..")}
	append(&parts, ..to[common:])
	if len(parts) == 0 {return "."}
	return strings.join(parts[:], "/")
}

// posixpath.dirname
python_dirname :: proc(path: string) -> string {
	head := path[:strings.last_index_byte(path, '/') + 1]
	if trimmed := strings.trim_right(head, "/"); trimmed != "" {return trimmed}
	return head
}

working_directory :: proc() -> string {
	cwd, _ := os.get_working_directory(context.allocator)
	return cwd
}

codegen_output_directory :: proc(manifest_path: string) -> string {
	out_dir := python_dirname(manifest_path)
	return out_dir if out_dir != "" else "."
}

join_part :: proc(dir, name: string) -> string {
	if strings.has_prefix(name, "/") {return name}
	return join_path(dir, name)
}

variables_find :: proc(variables: []Variable, name: Json_Data) -> (Variable, bool) {
	s, is_string := name.(string)
	if !is_string {return {}, false}
	for v in variables {
		if v.name == s {return v, true}
	}
	return {}, false
}

Variable :: struct {
	name: string,
	type: Json_Data,
}

Exp_Field :: struct {
	name: string,
	info: Type_Info,
}

value_blocks :: proc(fields: []Exp_Field, separator: string) -> string {
	blocks := make([]string, len(fields))
	for f, i in fields {
		out := strings.builder_make()
		field_block(&out, Struct_Field{f.name, Json_Data(f.name), f.info}, strings.concatenate({"q.field_value(row, ", json_quote(f.name), ")"}))
		blocks[i] = strings.to_string(out)
	}
	return strings.join(blocks, separator)
}

record_decl :: proc(name: string, fields: []Exp_Field) -> string {
	lines := make([]string, len(fields))
	for f, i in fields {lines[i] = strings.concatenate({"    ", f.name, ": ", f.info.otype, ","})}
	return strings.concatenate({name, " :: struct {\n", strings.join(lines, "\n"), "\n}"})
}

// Pure. The two generated files of a manifest, its spec and the typechecked IR.
// err is the complete message; cwd only resolves relative paths.
codegen_render :: proc(in_: Codegen_Input, cwd: string) -> (files: [2]Output_File, err: string, ok: bool) {
	g := new(Generator)
	files, ok = codegen_generate(g, in_, cwd)
	if !ok {
		if g.err == "" {g.err = "codegen: generation failed"}
		return {}, g.err, false
	}
	return files, "", true
}

// The command arena owns the fingerprint text.
codegen_fingerprint :: proc(in_: Codegen_Input) -> string {
	digest_input := make([dynamic]byte, 0, len(in_.spec_bytes) + 1 + len(in_.manifest_bytes))
	append(&digest_input, ..in_.spec_bytes)
	append(&digest_input, 0)
	append(&digest_input, ..in_.manifest_bytes)
	hasher: sha2.Context_256
	sha2.init_256(&hasher)
	sha2.update(&hasher, digest_input[:])
	digest: [sha2.DIGEST_SIZE_256]byte
	sha2.final(&hasher, digest[:])
	return hex_text(digest[:])
}

// lifetime: the caller owns g and the IR data borrowed by the returned module.
codegen_module :: proc(g: ^Generator, manifest: Json_Dict, modules: Json_List, spec: string) -> (mod: Json_Data, ok: bool) {
	wanted, has_wanted := json_get(manifest, "module")
	if has_wanted && json_truthy(wanted) {
		for candidate in modules {
			name, found := dict_get(g, candidate, "name", "a module") or_return
			if found && json_equal(name, wanted) {
				mod = candidate
				break
			}
		}
	} else if len(modules) == 1 {
		mod = modules[0]
	}
	if mod == nil || !json_truthy(mod) {
		return nil, die(g, "module not found or ambiguous in ", spec)
	}
	return mod, true
}

// lifetime: the caller owns g and the IR data borrowed by the variables.
// The command arena owns the returned array.
codegen_variables :: proc(g: ^Generator, mod: Json_Data, modules: Json_List) -> (variables: [dynamic]Variable, ok: bool) {
	building := make([dynamic]Variable)
	declarations := dict_need(g, mod, "declarations", "a module") or_return
	list, list_ok := declarations.(Json_List)
	if !list_ok {return nil, wrong_shape(g, "the declarations")}
	for d in list {
		kind, _ := dict_get(g, d, "kind", "a declaration") or_return
		kind_text, _ := kind.(string)
		if kind_text == "typedef" {
			type, found := dict_get(g, d, "type", "a typedef") or_return
			if found && json_truthy(type) {
				name := need_string(g, d, "name", "a typedef") or_return
				g.typedefs[name] = type
			}
		}
		if kind_text == "var" {
			name := dict_need(g, d, "name", "a variable") or_return
			checked := ident(g, name, "variable") or_return
			annotation, _ := dict_get(g, d, "typeAnnotation", "a variable") or_return
			append(&building, Variable{checked, annotation})
		}
		if kind_text == "import" {
			codegen_import_types(g, d, modules) or_return
		}
	}
	return building, true
}

// Import aliases expose the module’s types under the qualified prefix.
// lifetime: the caller owns g and the IR data recorded in it.
codegen_import_types :: proc(g: ^Generator, declaration: Json_Data, modules: Json_List) -> (ok: bool) {
	qualified, found := dict_get(g, declaration, "qualifiedName", "an import") or_return
	if found && json_truthy(qualified) {
		prefix := text_of(g, qualified, "an import") or_return
		proto, _ := dict_get(g, declaration, "protoName", "an import") or_return
		imported: Json_Data
		for candidate in modules {
			name, _ := dict_get(g, candidate, "name", "a module") or_return
			if json_equal(name, proto) {
				imported = candidate
				break
			}
		}
		if imported == nil || !json_truthy(imported) {
			shown := text_of(g, proto, "an import") or_return
			return die(g, "imported module ", shown, " is not part of the typechecked IR")
		}
		inner := dict_need(g, imported, "declarations", "a module") or_return
		inner_list, inner_ok := inner.(Json_List)
		if !inner_ok {return wrong_shape(g, "the declarations")}
		for td in inner_list {
			td_kind, _ := dict_get(g, td, "kind", "a declaration") or_return
			if s, is_string := td_kind.(string); !is_string || s != "typedef" {continue}
			type, has_type := dict_get(g, td, "type", "a typedef") or_return
			if !has_type || !json_truthy(type) {continue}
			name := need_string(g, td, "name", "a typedef") or_return
			g.typedefs[strings.concatenate({prefix, "::", name})] = type
		}
	}
	return true
}

// lifetime: the caller owns g and chosen. The command arena owns both returned strings.
codegen_action :: proc(g: ^Generator, variables: []Variable, chosen: ^map[string]bool) -> (declaration, decode: string, ok: bool) {
	action, action_is_dict := g.action.(Json_Dict)
	single, has_var := json_get(action, "var")
	several, has_vars := json_get(action, "vars")
	several_list, vars_is_list := several.(Json_List)
	switch {
	case action_is_dict && has_var && json_truthy(single):
		v, found := variables_find(variables, single)
		if !found {
			shown := text_of(g, single, "action") or_return
			return "", "", die(g, "action var ", shown, " is not declared")
		}
		chosen^[v.name] = true
		r := info(g, v.type, "Action") or_return
		kind := kind_of(g, v.type) or_return
		is_sum := false
		if kind == "const" {
			name := need_string(g, v.type, "name", "a type name") or_return
			if td, known := g.typedefs[name]; known {
				td_kind := kind_of(g, td) or_return
				is_sum = td_kind == "sum"
			}
		}
		if !is_sum {return "", "", die(g, "action var ", v.name, " must have a named sum type")}
		if r.otype != "Action" {declaration = strings.concatenate({"Action :: ", r.otype})}
		decode = strings.concatenate({"    return ", r.dec, "(q.field_value(row, ", json_quote(v.name), "), a)"})
	case action_is_dict && has_vars && vars_is_list:
		fields := make([dynamic]Exp_Field)
		for n in several_list {
			v, found := variables_find(variables, n)
			if !found {
				shown := text_of(g, n, "action") or_return
				return "", "", die(g, "action var ", shown, " is not declared")
			}
			if v.name in chosen^ {continue}
			chosen^[v.name] = true
			child := info(g, v.type, strings.concatenate({"Action.", v.name})) or_return
			append(&fields, Exp_Field{v.name, child})
		}
		declaration = record_decl("Action", fields[:])
		parts := make([dynamic]string)
		append(&parts, "    r: Action")
		if len(fields) > 0 {append(&parts, value_blocks(fields[:], "\n"))}
		append(&parts, "    return r, nil")
		decode = strings.join(parts[:], "\n")
	case:
		return "", "", die(g, "manifest \"action\" must be {\"var\": name} or {\"vars\": [names]}")
	}
	return declaration, decode, true
}

codegen_generate :: proc(g: ^Generator, in_: Codegen_Input, cwd: string) -> (files: [2]Output_File, ok: bool) {
	m := in_.manifest
	manifest := m.value.(Json_Dict)
	g.action, _ = json_get(manifest, "action")

	fingerprint := codegen_fingerprint(in_)

	modules_value := dict_need(g, in_.ir, "modules", "the typechecked IR") or_return
	modules, is_list := modules_value.(Json_List)
	if !is_list {return files, wrong_shape(g, "the module list")}
	mod := codegen_module(g, manifest, modules, m.spec) or_return
	variables := codegen_variables(g, mod, modules) or_return
	mod_name, _ := dict_get(g, mod, "name", "a module") or_return
	if len(variables) == 0 {
		shown := text_of(g, mod_name, "a module name") or_return
		return files, die(g, "module ", shown, " declares no variables")
	}

	int_value, has_ints := json_get(manifest, "int_types")
	if has_ints && json_truthy(int_value) {
		entries, is_dict := int_value.(Json_Dict)
		if !is_dict {return files, wrong_shape(g, "int_types")}
		g.int_types.entries = entries
	}
	fallback, has_fallback := json_get(g.int_types.entries, "default")
	g.int_types.fallback = fallback if has_fallback && json_truthy(fallback) else Json_Data(string("i64"))

	all_names := make([]string, len(variables))
	for v, i in variables {all_names[i] = v.name}

	chosen := make(map[string]bool)
	action_decl, action_decode := codegen_action(g, variables[:], &chosen) or_return

	expected := make([dynamic]Variable)
	for v in variables {
		if !chosen[v.name] {append(&expected, v)}
	}
	if len(expected) == 0 {
		return files, die(g, "no state variables remain after removing the action variables")
	}
	exp_fields := make([]Exp_Field, len(expected))
	for v, i in expected {
		child := info(g, v.type, strings.concatenate({"Expected.", v.name})) or_return
		exp_fields[i] = Exp_Field{v.name, child}
	}
	if action_decl != "" && "Action" in g.decls {
		return files, die(g, "type name \"Action\" collides with the generated Action declaration")
	}
	for pair in g.int_types.entries {
		if pair.key != "default" && !g.used_paths[pair.key] {
			return files, die(g, "int_types key \"", pair.key, "\" matches no integer field or variable path (typo?)")
		}
	}
	expected_decl := record_decl("Expected", exp_fields)
	suffix := ""
	if json_truthy(mod_name) {
		shown := text_of(g, mod_name, "a module name") or_return
		suffix = strings.concatenate({" (module ", shown, ")"})
	}
	header := strings.concatenate({"// Code generated by raven-quint codegen from ", m.spec, suffix, ". DO NOT EDIT.\n// raven-codegen-fingerprint: ", fingerprint, "\n"})

	out_dir := codegen_output_directory(m.path)
	q_import := relative_path("quint-odin", out_dir, cwd)
	quoted_import := json_quote(q_import)

	sections := make([dynamic]string)
	for d in sorted_values(g.decls) {
		if d != "" {append(&sections, d)}
	}
	append(&sections, expected_decl)
	if action_decl != "" {append(&sections, action_decl)}
	entry_import := strings.concatenate({"import q ", quoted_import, "\n\n"}) if g.uses_entry else ""
	types := strings.concatenate({header, "package ", m.package_name, "\n\n", entry_import, strings.join(sections[:], "\n\n"), "\n"})

	quoted_names := make([]string, len(all_names))
	for n, i in all_names {quoted_names[i] = json_quote(n)}
	names_json := strings.join(quoted_names, ", ")
	adapter := strings.concatenate({
		header, "package ", m.package_name, "\n\n",
		"import \"core:mem\"\nimport q ", quoted_import, "\n\n",
		"// Slices are allocated from `a`; use an arena and release it as a whole.\n",
		strings.join(sorted_values(g.decoders), "\n\n"),
		"\n\n",
		"decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {\n",
		"    q.require_exact_fields(row, {", names_json, "}) or_return\n",
		value_blocks(exp_fields, "\n"), "\n",
		"    return\n}\n\n",
		"decode_action :: proc(row: q.Record, a: mem.Allocator) -> (Action, q.Decode_Error) {\n",
		"    if e := q.require_exact_fields(row, {", names_json, "}); e != nil { return {}, e }\n",
		action_decode, "\n",
		"}\n",
	})
	files[0] = {normalize_path(join_part(out_dir, strings.concatenate({m.prefix, "_types.gen.odin"}))), types}
	files[1] = {normalize_path(join_part(out_dir, strings.concatenate({m.prefix, "_adapter.gen.odin"}))), adapter}
	return files, true
}

// Python's == between two JSON values, as far as names need it.
json_equal :: proc(a, b: Json_Data) -> bool {
	switch x in a {
	case string:
		y, ok := b.(string)
		return ok && x == y
	case bool:
		y, ok := b.(bool)
		return ok && x == y
	case Json_Number_Int:
		y, ok := b.(Json_Number_Int)
		return ok && x == y
	case f64:
		y, ok := b.(f64)
		return ok && x == y
	case Json_Kind_Null:
		_, ok := b.(Json_Kind_Null)
		return ok
	case Json_List, Json_Dict:
		return false
	}
	return b == nil
}

// The manifest as far as it is read before the spec. message is the complete text of a
// refusal.
read_manifest :: proc(path: string, data: []byte) -> (m: Manifest, message: string, failure: Text_Error) {
	text, decode_err := decode_utf8_strict(data)
	if decode_err.kind != "" {return m, "", decode_err}
	value, json_err := json_loads(text)
	if json_err.kind != "" {return m, "", json_err}
	m.path, m.value = path, value
	dict, is_dict := value.(Json_Dict)
	for key in ([]string{"spec", "package", "prefix"}) {
		item, found := json_get(dict, key)
		if !is_dict || !found || !json_truthy(item) {
			return m, strings.concatenate({"codegen: manifest ", path, " lacks \"", key, "\""}), {}
		}
	}
	spec_value, _ := json_get(dict, "spec")
	package_value, _ := json_get(dict, "package")
	prefix_value, _ := json_get(dict, "prefix")
	spec, spec_ok := spec_value.(string)
	package_name, package_ok := json_scalar_text(package_value)
	prefix, prefix_ok := json_scalar_text(prefix_value)
	if !spec_ok || !package_ok || !prefix_ok {
		return m, strings.concatenate({"codegen: unexpected shape of manifest ", path}), {}
	}
	m.spec, m.package_name, m.prefix = spec, package_name, prefix
	return m, "", {}
}

codegen_die :: proc(parts: ..string) -> int {
	write_stderr(strings.concatenate({"codegen: ", strings.concatenate(parts), "\n"}))
	return EXIT_FAILURE
}

// Runs `quint typecheck` and reads its IR. code is non-zero after a reported failure.
typecheck_spec :: proc(spec, output: string) -> (ir: Json_Data, code: int) {
	scratch, err := make_scratch(output, "typecheck.")
	if err.kind != "" {return nil, report_uncaught(err)}
	defer os.remove_all(scratch)
	result_path := join_path(absolute(scratch), "result.json")
	quint := os.get_env_alloc(tool_env_name("quint"), context.allocator)
	child, spawn_err := run_captured({quint if quint != "" else "quint", "typecheck", spec, "--out", result_path})
	status := "null"
	if spawn_err.kind == "" {
		if _, e := decode_utf8_strict(child.stdout); e.kind != "" {return nil, report_uncaught(e)}
		if _, e := decode_utf8_strict(child.stderr); e.kind != "" {return nil, report_uncaught(e)}
		status = fmt.aprintf("%d", child.status)
	}
	if spawn_err.kind != "" || child.status != 0 {
		return nil, codegen_die("quint typecheck ", spec, " failed (status ", status, "); run `quint typecheck ", spec, "` for details")
	}
	text, text_err := read_text_file(result_path)
	if text_err.kind != "" {return nil, report_uncaught(text_err)}
	value, json_err := json_loads(text)
	if json_err.kind != "" {return nil, report_uncaught(json_err)}
	dict, is_dict := value.(Json_Dict)
	if !is_dict {return nil, codegen_die("unexpected shape of the typechecked IR")}
	errors, found := json_get(dict, "errors")
	if found && json_truthy(errors) {
		return nil, codegen_die("typecheck errors in ", spec, ": ", json_dumps(errors))
	}
	return value, 0
}

// The former codegen.py: mode is "generate" or "check".
cmd_codegen :: proc(mode, manifest: string) -> int {
	// Release per-manifest allocations (IR JSON, parsed structures, rendered source) on return.
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) == nil {
		defer virtual.arena_destroy(&arena)
		if context.allocator.procedure == fatal_allocator_proc {
			faults := cast(^Fatal_Allocator)context.allocator.data
			saved := faults.backing
			faults.backing = virtual.arena_allocator(&arena)
			defer faults.backing = saved
			return cmd_codegen_in(mode, manifest)
		}
		saved_alloc := context.allocator
		faults := Fatal_Allocator{backing = virtual.arena_allocator(&arena)}
		context.allocator = fatal_allocator(&faults)
		defer context.allocator = saved_alloc
		return cmd_codegen_in(mode, manifest)
	}
	return cmd_codegen_in(mode, manifest)
}

cmd_codegen_in :: proc(mode, manifest: string) -> int {
	if manifest == "" {return codegen_die("usage: codegen.py generate|check MANIFEST")}
	if !os.exists(manifest) {return codegen_die("no such manifest: ", manifest)}
	cwd := working_directory()
	path := manifest
	if absolute_normal(manifest, cwd) == manifest {path = relative_path(manifest, ".", cwd)}
	manifest_bytes, read_err := read_file(path)
	if read_err.kind != "" {return report_uncaught(read_err)}
	m, message, failure := read_manifest(path, manifest_bytes)
	if failure.kind != "" {return report_uncaught(failure)}
	if message != "" {
		write_stderr(strings.concatenate({message, "\n"}))
		return EXIT_FAILURE
	}
	spec_bytes, spec_err := read_file(m.spec)
	if spec_err.kind != "" {return report_uncaught(spec_err)}
	out, setup_code := use_output()
	if setup_code != 0 {return setup_code}
	ir, code := typecheck_spec(m.spec, out.dir)
	if code != 0 {return code}
	files, err, ok := codegen_render({m, manifest_bytes, spec_bytes, ir}, cwd)
	if !ok {
		write_stderr(strings.concatenate({err, "\n"}))
		return EXIT_FAILURE
	}
	if mode == "generate" {
		for file in files {
			if encoding := encode_error(file.data); encoding.kind != "" {return report_uncaught(encoding)}
		}
		publish_err: Text_Error
		when ODIN_OS == .Darwin || ODIN_OS == .Linux {
			publish_err = publish_files(files[:], skip_identical = true)
		} else {
			publish_err = publish_files(files[:])
		}
		if publish_err.kind != "" {return report_uncaught(publish_err)}
		for file in files {os.write_string(os.stdout, strings.concatenate({"wrote ", file.path, "\n"}))}
		return 0
	}
	bad := 0
	for file in files {
		if !os.exists(file.path) {
			write_stderr(strings.concatenate({"codegen: missing ", file.path, "\n"}))
			bad += 1
			continue
		}
		current, current_err := read_file(file.path)
		if current_err.kind != "" {return report_uncaught(current_err)}
		if decode_utf8_replace(current) != file.data {
			write_stderr(strings.concatenate({"codegen: ", file.path, " is stale or edited; run raven-quint codegen ", manifest, "\n"}))
			bad += 1
		}
	}
	if bad > 0 {return EXIT_FAILURE}
	os.write_string(os.stdout, "codegen: 2 files up to date\n")
	return 0
}
