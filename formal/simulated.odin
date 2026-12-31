package formal

import "core:strings"

@(private)
is_parameterless_definition :: proc(decl: Quint_Object) -> bool {
	expr := qobj(decl, "expr")
	return qstr(decl, "kind") == "def" && expr != nil && qstr(expr, "kind") != "lambda"
}

@(private)
is_value_definition :: proc(decl: Quint_Object) -> bool {
	qualifier := qstr(decl, "qualifier")
	return is_parameterless_definition(decl) && qualifier != "action" && is_qualifier(qualifier)
}

// False leaves the definition check to Quint compile.
simulated_definition :: proc(simulated, main, name: string) -> bool {
	if main == "" || name == "" || strings.contains(name, "::") {return false}
	root, ok := quint_json_parse(simulated)
	if !ok || !result_has_no_errors(root) {return false}
	selected: Quint_Object
	for entry in qarray(root, "modules") {
		module := entry.(Quint_Object) or_else nil
		if qstr(module, "name") != main {continue}
		if selected != nil {return false}
		selected = module
	}
	found: Quint_Object
	for entry in qarray(selected, "declarations") {
		decl := entry.(Quint_Object) or_else nil
		if qstr(decl, "name") != name {continue}
		if found != nil {return false}
		found = decl
	}
	return is_value_definition(found)
}
