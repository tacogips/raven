package formal

import "core:strings"

// Quint 0.35.1 compile supplies the selected q:: definitions and their lookup
// entries. Typecheck supplies the original declaration IDs and import layout.
// Parsed objects and the joined IR live in the caller's arena.
joined_model :: proc(compiled, typechecked: string) -> (model: Quint_Object, problem: string) {
	root, parsed := quint_json_parse(compiled)
	if !parsed || !quint_array_field(root, "errors") || !result_has_no_errors(root) {
		return nil, "invalid compiled model"
	}
	if typechecked == "" {return root, ""}
	original, checked := quint_json_parse(typechecked)
	if !checked || !quint_array_field(original, "errors") || !result_has_no_errors(original) {
		return nil, "invalid typechecked model"
	}
	main := qstr(root, "main")
	compiled_modules := qarray(root, "modules")
	if len(compiled_modules) != 1 || !quint_identifier(main) {return nil, "expected one compiled main module"}
	compiled_main := compiled_modules[0].(Quint_Object) or_else nil
	if qstr(compiled_main, "name") != main || !quint_array_field(compiled_main, "declarations") {
		return nil, "invalid compiled main module"
	}

	modules := qarray(original, "modules")
	selected: Quint_Object
	for item, i in modules {
		module := item.(Quint_Object) or_else nil
		name := qstr(module, "name")
		if !quint_identifier(name) || !quint_array_field(module, "declarations") {
			return nil, "invalid typechecked module"
		}
		for previous in modules[:i] {
			if qstr(previous.(Quint_Object), "name") == name {return nil, "duplicate typechecked module"}
		}
		for declaration in qarray(module, "declarations") {
			decl := declaration.(Quint_Object) or_else nil
			if decl == nil || strings.has_prefix(qstr(decl, "name"), "q::") {
				return nil, "invalid declaration in typechecked model"
			}
		}
		if name == main {selected = module}
	}
	if selected == nil {return nil, "typechecked model is missing its main module"}

	before := qarray(selected, "declarations")
	additions := qarray(compiled_main, "declarations")
	count := 0
	for item in additions {
		decl := item.(Quint_Object) or_else nil
		if decl == nil {return nil, "invalid compiled declaration"}
		name := qstr(decl, "name")
		if !strings.has_prefix(name, "q::") {continue}
		if qstr(decl, "kind") != "def" || !quint_name(name) || qobj(decl, "expr") == nil {
			return nil, "invalid compiled selection"
		}
		count += 1
	}
	if count == 0 || count > max(int)-len(before) {return nil, "missing compiled selections"}
	merged, err := make(Quint_Array, len(before)+count, len(before)+count, context.allocator)
	if err != nil {return nil, "cannot allocate joined declarations"}
	copy(merged[:], before[:])
	next := len(before)
	for item in additions {
		if strings.has_prefix(qstr(item.(Quint_Object), "name"), "q::") {
			merged[next] = item
			next += 1
		}
	}
	// Both keys already exist. Replace their values after the join is complete.
	selected["declarations"] = merged
	root["modules"] = modules
	return root, ""
}
