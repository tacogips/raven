package formal

import "core:fmt"
import "core:slice"
import "core:strings"

@(private)
IR_Declaration :: struct {
	node: Quint_Object,
	module: string,
}

@(private)
Quint_IR :: struct {
	main: string,
	table, types, effects: Quint_Object,
	modules: map[string]Quint_Array,
	declarations: map[string]IR_Declaration,
	selected: map[string]Quint_Object,
	invariants: Quint_Array,
}

@(private)
qobj :: proc(object: Quint_Object, key: string) -> Quint_Object {
	return object[key].(Quint_Object) or_else nil
}

@(private)
qarray :: proc(object: Quint_Object, key: string) -> Quint_Array {
	return object[key].(Quint_Array) or_else nil
}

@(private)
quint_array_field :: proc(object: Quint_Object, key: string) -> bool {
	_, ok := object[key].(Quint_Array)
	return ok
}

@(private)
quint_object_field :: proc(object: Quint_Object, key: string) -> bool {
	_, ok := object[key].(Quint_Object)
	return ok
}

@(private)
integer_token :: proc(text: string) -> bool {
	digits := strings.trim_prefix(text, "-")
	if digits == "" {return false}
	for digit in transmute([]byte)digits {
		if digit < '0' || digit > '9' {return false}
	}
	return true
}

@(private)
ir_id :: proc(node: Quint_Object) -> string {
	number := qnum(node, "id")
	if !integer_token(number) || strings.has_prefix(number, "-") {return ""}
	return number
}

// Field schemas are closed. Optional fields may be absent, never a substitute
// for a required field of the same object.
@(private)
ir_shape :: proc(object: Quint_Object, required, optional: []string) -> string {
	for key in required {
		if !(key in object) {return strings.concatenate({"missing field ", key})}
	}
	for key in object {
		if !slice.contains(required, key) && !slice.contains(optional, key) {
			return strings.concatenate({"unknown field ", key})
		}
	}
	return ""
}

@(private)
ir_decl_shape :: proc(node: Quint_Object, local: bool) -> string {
	kind := qstr(node, "kind")
	if local && kind != "def" {return strings.concatenate({"local declaration ", kind})}
	switch kind {
	case "def":
		if !quint_name(qstr(node, "name")) || qstr(node, "qualifier") == "" || qobj(node, "expr") == nil {
			return "invalid definition"
		}
		return ir_shape(node, {"kind", "id", "name", "qualifier", "expr"},
			{"typeAnnotation"} if local else {"typeAnnotation", "doc"})
	case "var":
		if !quint_identifier(qstr(node, "name")) || qobj(node, "typeAnnotation") == nil || !integer_token(qnum(node, "depth")) {
			return "invalid variable"
		}
		return ir_shape(node, {"kind", "id", "name", "typeAnnotation", "depth"}, {"doc"})
	case "typedef":
		if !quint_identifier(qstr(node, "name")) || !integer_token(qnum(node, "depth")) {return "invalid type definition"}
		return ir_shape(node, {"kind", "id", "name", "depth"}, {"type", "params", "doc"})
	case "import", "export":
		if !quint_name(qstr(node, "protoName")) {return strings.concatenate({"invalid ", kind})}
		return ir_shape(node, {"kind", "id", "protoName"},
			{"defName", "qualifiedName", "fromSource", "doc"} if kind == "import" else {"defName", "qualifiedName", "doc"})
	}
	return strings.concatenate({"declaration ", kind})
}

@(private)
ir_read :: proc(text: string, modules := "") -> (ir: Quint_IR, problem: string) {
	root, join_problem := joined_model(text, modules)
	if join_problem != "" {return {}, join_problem}
	if issue := ir_shape(root, {"stage", "main", "modules", "table", "types", "effects", "errors", "warnings", "invariants"}, {}); issue != "" {
		return {}, strings.concatenate({issue, " of the compiled model"})
	}
	ir.main, ir.table, ir.types, ir.effects = qstr(root, "main"), qobj(root, "table"), qobj(root, "types"), qobj(root, "effects")
	ir.invariants = qarray(root, "invariants")
	if qstr(root, "stage") == "" || !quint_identifier(ir.main) || !quint_object_field(root, "table") || !quint_object_field(root, "types") ||
	   !quint_object_field(root, "effects") || !quint_array_field(root, "errors") || !result_has_no_errors(root) ||
	   !quint_array_field(root, "warnings") || !quint_array_field(root, "invariants") {
		return {}, "invalid compiled model"
	}
	ir.declarations = make(map[string]IR_Declaration)
	ir.selected = make(map[string]Quint_Object)
	ir.modules = make(map[string]Quint_Array)
	for value in qarray(root, "modules") {
		module := value.(Quint_Object) or_else nil
		name := qstr(module, "name")
		if !quint_identifier(name) || ir_id(module) == "" || !quint_array_field(module, "declarations") {
			return {}, "invalid module in compiled model"
		}
		if issue := ir_shape(module, {"id", "name", "declarations"}, {"doc"}); issue != "" {
			return {}, strings.concatenate({issue, " of module ", name})
		}
		if name in ir.modules {return {}, strings.concatenate({"two modules named ", name})}
		ir.modules[name] = qarray(module, "declarations")
		for item in qarray(module, "declarations") {
			decl := item.(Quint_Object) or_else nil
			id := ir_id(decl)
			if id == "" || id in ir.declarations {return {}, strings.concatenate({"invalid or duplicate declaration ID in module ", name})}
			if issue := ir_decl_shape(decl, false); issue != "" {
				return {}, fmt.aprintf("%s in %s%s", issue, name, strings.concatenate({"::", qstr(decl, "name")}) if qstr(decl, "name") != "" else "")
			}
			ir.declarations[id] = {decl, name}
			decl_name := qstr(decl, "name")
			if name == ir.main && strings.has_prefix(decl_name, "q::") {
				if decl_name in ir.selected {return {}, strings.concatenate({"duplicate ", decl_name, " in ", name})}
				ir.selected[decl_name] = qobj(decl, "expr")
			}
		}
	}
	if !(ir.main in ir.modules) {return {}, strings.concatenate({"missing main module ", ir.main})}
	return
}

@(private)
ir_expr_shape :: proc(node: Quint_Object) -> string {
	if ir_id(node) == "" {return "missing or invalid node id"}
	switch kind := qstr(node, "kind"); kind {
	case "int":
		if !integer_token(qnum(node, "value")) {return "invalid integer"}
		return ir_shape(node, {"kind", "id", "value"}, {})
	case "bool":
		if _, ok := node["value"].(bool); !ok {return "invalid boolean"}
		return ir_shape(node, {"kind", "id", "value"}, {})
	case "str":
		if _, ok := node["value"].(string); !ok {return "invalid string"}
		return ir_shape(node, {"kind", "id", "value"}, {})
	case "name":
		if !quint_name(qstr(node, "name")) && qstr(node, "name") != "_" {return "invalid name"}
		return ir_shape(node, {"kind", "id", "name"}, {})
	case "app":
		if !quint_name(qstr(node, "opcode")) || !quint_array_field(node, "args") {return "invalid application"}
		return ir_shape(node, {"kind", "id", "opcode", "args"}, {})
	case "lambda":
		if !quint_array_field(node, "params") || qobj(node, "expr") == nil || qstr(node, "qualifier") == "" {return "invalid lambda"}
		return ir_shape(node, {"kind", "id", "params", "qualifier", "expr"}, {})
	case "let":
		if qobj(node, "opdef") == nil || qobj(node, "expr") == nil {return "invalid let"}
		return ir_shape(node, {"kind", "id", "opdef", "expr"}, {})
	}
	return strings.concatenate({"node ", qstr(node, "kind")})
}

@(private)
ir_parameters :: proc(node: Quint_Object) -> (params: []Quint_Object, problem: string) {
	if issue := ir_expr_shape(node); issue != "" {return nil, issue}
	if qstr(node, "kind") != "lambda" {return nil, "expected a lambda"}
	switch qstr(node, "qualifier") {
	case "def", "puredef", "action", "val", "pureval", "invariant":
	case: return nil, strings.concatenate({"lambda qualifier ", qstr(node, "qualifier")})
	}
	raw := qarray(node, "params")
	params = make([]Quint_Object, len(raw))
	for value, i in raw {
		p := value.(Quint_Object) or_else nil
		if ir_id(p) == "" || !quint_identifier(qstr(p, "name")) {return nil, "invalid parameter"}
		if issue := ir_shape(p, {"id", "name"}, {"typeAnnotation"}); issue != "" {return nil, strings.concatenate({issue, " of parameter"})}
		for earlier in params[:i] {
			if ir_id(earlier) == ir_id(p) {return nil, "duplicate parameter id"}
		}
		params[i] = p
	}
	return
}

@(private)
IR_Operator :: enum {
	Unknown, Total, And, Or, All, Any, Implies, If, Assign, Match,
	Collection, Select, Fold, Set_By, Partial, One_Of,
}

@(private)
ir_operator :: proc(name: string, args: []Quint_JSON) -> (kind: IR_Operator, valid: bool) {
	arity := -1
	kind = .Total
	switch name {
	case "eq", "neq", "iff", "ilt", "ilte", "igt", "igte", "iadd", "isub", "imul",
	     "contains", "in", "union", "intersect", "exclude", "subseteq", "to", "append",
	     "concat", "range", "allListsUpTo", "field", "item", "variant", "setOfMaps":
		arity = 2
	case "not", "iuminus", "size", "powerset", "flatten", "keys", "length", "indices":
		arity = 1
	case "put", "with":
		arity = 3
	case "Set", "List", "Tup", "tuples":
	case "Map":
		for item in args {
			pair := item.(Quint_Object) or_else nil
			if qstr(pair, "kind") != "app" || qstr(pair, "opcode") != "Tup" || len(qarray(pair, "args")) != 2 {
				return kind, false
			}
		}
	case "Rec":
		if len(args)%2 != 0 {return kind, false}
		for i := 0; i < len(args); i += 2 {
			if qstr(args[i].(Quint_Object) or_else nil, "kind") != "str" {return kind, false}
		}
	case "and": kind = .And
	case "or": kind = .Or
	case "actionAll": kind = .All
	case "actionAny": kind = .Any
	case "implies": kind, arity = .Implies, 2
	case "ite": kind, arity = .If, 3
	case "assign": kind, arity = .Assign, 2
	case "matchVariant": return .Match, len(args) >= 3 && len(args)%2 == 1
	case "forall", "exists", "filter", "map", "mapBy": kind, arity = .Collection, 2
	case "select": kind, arity = .Select, 2
	case "fold", "foldl", "foldr": kind, arity = .Fold, 3
	case "setBy": kind, arity = .Set_By, 3
	case "get", "nth", "idiv", "imod", "ipow": kind, arity = .Partial, 2
	case "head", "tail", "assert", "setToMap": kind, arity = .Partial, 1
	case "set", "replaceAt", "slice": kind, arity = .Partial, 3
	case "oneOf": kind, arity = .One_Of, 1
	case: return .Unknown, false
	}
	return kind, arity == -1 || arity == len(args)
}

@(private)
ir_value_text :: proc(value: Quint_Object, depth := 0) -> (string, bool) {
	if depth > 256 {return "", false}
	switch qstr(value, "kind") {
	case "int":
		n := qnum(value, "value")
		return n, integer_token(n)
	case "str":
		text, ok := value["value"].(string)
		if !ok {return "", false}
		return quint_literal(text)
	case "bool":
		b, ok := value["value"].(bool)
		return "true" if b else "false", ok
	case "app":
		op := qstr(value, "opcode")
		switch op {
		case "Rec", "Tup", "List", "Set", "Map", "variant":
		case: return "", false
		}
		args := qarray(value, "args")
		if !quint_array_field(value, "args") {return "", false}
		parts := make([]string, len(args))
		for child, i in args {
			text, ok := ir_value_text(child.(Quint_Object) or_else nil, depth+1)
			if !ok {return "", false}
			parts[i] = text
		}
		return fmt.aprintf("%s(%s)", op, strings.join(parts, ", ")), true
	}
	return "", false
}

@(private)
ir_state :: proc(state: Quint_Object) -> ([]string, bool) {
	if qstr(state, "kind") != "app" || qstr(state, "opcode") != "Rec" {return nil, false}
	args := qarray(state, "args")
	if !quint_array_field(state, "args") || len(args)%2 != 0 {return nil, false}
	lines := make([]string, len(args)/2)
	seen := make(map[string]bool)
	for i in 0..<len(lines) {
		field := args[i*2].(Quint_Object) or_else nil
		name := qstr(field, "value")
		if qstr(field, "kind") != "str" || name == "" || seen[name] {return nil, false}
		seen[name] = true
		value, ok := ir_value_text(args[i*2+1].(Quint_Object) or_else nil)
		if !ok {return nil, false}
		lines[i] = fmt.aprintf("%s = %s", name, value)
	}
	slice.sort(lines)
	return lines, true
}
