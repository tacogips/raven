package formal

import "core:fmt"
import "core:slice"
import "core:strings"

// A condition is empty exactly when the expression has no obligations. A
// failed walk sets problem permanently and cannot produce a wrapper.
@(private)
Defined_Walk :: struct {
	ir: Quint_IR,
	modules: [dynamic]string,
	definitions: [dynamic]string,
	uses: [dynamic]string,
	opaque_guards: [dynamic]string,
	set_fold: bool,
	memo: map[string]string,
	visiting: map[string]bool,
	next_name, depth: int,
	location: string,
	problem: string,
}

@(private)
Binding :: struct {
	id, value, condition: string,
	operator, action: bool,
	arity: int,
}

@(private)
Scope :: struct {
	parent: ^Scope,
	items: []Binding,
}

@(private)
Local_Line :: struct {
	name, text: string,
	expr: Quint_Object,
	scope: ^Scope,
}

@(private)
bad_form :: proc(w: ^Defined_Walk, detail: string) -> string {
	if w.problem == "" {w.problem = fmt.aprintf("%s in %s", detail, w.location)}
	return ""
}

@(private)
enter_walk :: proc(w: ^Defined_Walk) -> bool {
	if w.problem != "" {return false}
	if w.depth >= 512 {
		bad_form(w, "expression nesting exceeds 512")
		return false
	}
	w.depth += 1
	return true
}

@(private)
fresh :: proc(w: ^Defined_Walk, name: string) -> string {
	w.next_name += 1
	last := name[strings.last_index(name, "::")+2:] if strings.contains(name, "::") else name
	return fmt.aprintf("raven_%d_%s", w.next_name, last)
}

@(private)
conj :: proc(items: ..string) -> string {
	parts := make([dynamic]string)
	for item in items {
		if item != "" && !slice.contains(parts[:], item) {append(&parts, item)}
	}
	switch len(parts) {
	case 0: return ""
	case 1: return parts[0]
	}
	return call_text("and", parts[:])
}

@(private)
call_text :: proc(op: string, args: []string) -> string {
	return fmt.aprintf("%s(%s)", op, strings.join(args, ", "))
}

@(private)
given :: proc(c: string) -> string {
	return "true" if c == "" else c
}

@(private)
binding_for :: proc(scope: ^Scope, id: string) -> (Binding, bool) {
	for at := scope; at != nil; at = at.parent {
		for binding in at.items {
			if binding.id == id {return binding, true}
		}
	}
	return {}, false
}

@(private)
reference :: proc(w: ^Defined_Walk, e: Quint_Object) -> string {
	return ir_id(qobj(w.ir.table, ir_id(e)))
}

@(private)
is_qualifier :: proc(q: string, local := false) -> bool {
	switch q {
	case "val", "def", "pureval", "puredef", "action": return true
	case "invariant": return !local
	}
	return false
}

@(private)
module_alias :: proc(w: ^Defined_Walk, module: string) -> string {
	for name, i in w.modules {
		if name == module {return fmt.aprintf("raven_m%d", i)}
	}
	index := len(w.modules)
	append(&w.modules, module)
	return fmt.aprintf("raven_m%d", index)
}

@(private)
global_text :: proc(w: ^Defined_Walk, id: string) -> string {
	decl, found := w.ir.declarations[id]
	if !found {return bad_form(w, "unresolved definition")}
	kind, name := qstr(decl.node, "kind"), qstr(decl.node, "name")
	if kind == "def" && !is_qualifier(qstr(decl.node, "qualifier")) {
		return bad_form(w, fmt.aprintf("%s %s", qstr(decl.node, "qualifier"), name))
	}
	if kind != "def" && kind != "var" && kind != "typedef" {
		return bad_form(w, fmt.aprintf("%s %s", kind, name))
	}
	return fmt.aprintf("%s::%s", module_alias(w, decl.module), name)
}

@(private)
type_for :: proc(w: ^Defined_Walk, id: string) -> Quint_Object {
	return qobj(qobj(w.ir.types, id), "type")
}

@(private)
operator_parameter :: proc(w: ^Defined_Walk, p: Quint_Object) -> bool {
	return qstr(qobj(p, "typeAnnotation"), "kind") == "oper" || qstr(type_for(w, ir_id(p)), "kind") == "oper"
}

@(private)
has_operator_parameter :: proc(w: ^Defined_Walk, params: []Quint_Object) -> bool {
	for p in params {
		if operator_parameter(w, p) {return true}
	}
	return false
}

@(private)
type_text :: proc(w: ^Defined_Walk, t: Quint_Object, depth := 0) -> string {
	if depth >= 64 {return ""}
	kind := qstr(t, "kind")
	switch kind {
	case "int", "str", "bool": return kind
	case "const":
		id := reference(w, t)
		if qstr(w.ir.declarations[id].node, "kind") == "typedef" {return global_text(w, id)}
		name := qstr(t, "name")
		match := ""
		for candidate, decl in w.ir.declarations {
			if qstr(decl.node, "kind") != "typedef" || qstr(decl.node, "name") != name {continue}
			if match != "" {return ""}
			match = candidate
		}
		return global_text(w, match) if match != "" else ""
	case "set", "list":
		elem := type_text(w, qobj(t, "elem"), depth+1)
		if elem != "" {return fmt.aprintf("%s[%s]", "Set" if kind == "set" else "List", elem)}
	case "fun":
		arg := type_text(w, qobj(t, "arg"), depth+1)
		res := type_text(w, qobj(t, "res"), depth+1)
		if arg != "" && res != "" {return fmt.aprintf("(%s -> %s)", arg, res)}
	case "app":
		ctor := type_text(w, qobj(t, "ctor"), depth+1)
		if ctor == "" {return ""}
		args := qarray(t, "args")
		parts := make([]string, len(args))
		for a, i in args {
			parts[i] = type_text(w, a.(Quint_Object) or_else nil, depth+1)
			if parts[i] == "" {return ""}
		}
		return fmt.aprintf("%s[%s]", ctor, strings.join(parts, ", "))
	case "tup", "rec":
		row := qobj(t, "fields")
		if qstr(qobj(row, "other"), "kind") == "var" {return ""}
		fields := qarray(row, "fields")
		parts := make([]string, len(fields))
		for f, i in fields {
			field := f.(Quint_Object) or_else nil
			field_type := type_text(w, qobj(field, "fieldType"), depth+1)
			if field_type == "" {return ""}
			name := qstr(field, "fieldName")
			if kind == "rec" && !quint_identifier(name) {return ""}
			parts[i] = fmt.aprintf("%s: %s", name, field_type) if kind == "rec" else field_type
		}
		return fmt.aprintf("{{ %s }}", strings.join(parts, ", ")) if kind == "rec" else
			fmt.aprintf("(%s)", strings.join(parts, ", "))
	}
	return ""
}

@(private)
definition_signature :: proc(w: ^Defined_Walk, name: string, params: []Quint_Object, bindings: []Binding, want_types: bool) -> string {
	typed := want_types
	if len(params) == 0 {return fmt.aprintf("val %s%s", name, ": bool" if typed else "")}
	bare := make([]string, len(params))
	annotations := make([]string, len(params))
	for p, i in params {
		bare[i] = bindings[i].value
		if !typed {continue}
		t := type_text(w, qobj(p, "typeAnnotation"))
		if t == "" {t = type_text(w, type_for(w, ir_id(p)))}
		if t == "" {typed = false; continue}
		annotations[i] = fmt.aprintf("%s: %s", bare[i], t)
	}
	return fmt.aprintf("def %s(%s)%s", name, strings.join(annotations if typed else bare, ", "), ": bool" if typed else "")
}

@(private)
bind_parameters :: proc(w: ^Defined_Walk, params: []Quint_Object) -> []Binding {
	out := make([]Binding, len(params))
	for p, i in params {out[i] = {id = ir_id(p), value = fresh(w, qstr(p, "name"))}}
	return out
}

@(private)
companion :: proc(w: ^Defined_Walk, id: string) -> string {
	if condition, known := w.memo[id]; known {return condition}
	decl := w.ir.declarations[id].node
	if qstr(decl, "kind") != "def" {return bad_form(w, "expected a definition")}
	name, qualifier := qstr(decl, "name"), qstr(decl, "qualifier")
	if !is_qualifier(qualifier) {return bad_form(w, fmt.aprintf("%s %s", qualifier, name))}
	if w.visiting[id] {return bad_form(w, fmt.aprintf("recursive definition %s", name))}
	w.visiting[id] = true
	defer delete_key(&w.visiting, id)
	old := w.location
	w.location = name
	defer w.location = old
	expr := qobj(decl, "expr")
	body := expr
	params: []Quint_Object
	if qstr(expr, "kind") == "lambda" {
		var_issue: string
		params, var_issue = ir_parameters(expr)
		if var_issue != "" {return bad_form(w, var_issue)}
		if has_operator_parameter(w, params) {return bad_form(w, "operator as a value")}
		body = qobj(expr, "expr")
	}
	bindings := bind_parameters(w, params)
	scope := Scope{items = bindings}
	condition := condition_of(w, body, &scope)
	if condition != "" {
		n := fresh(w, fmt.aprintf("ok_%s", name))
		append(&w.definitions, fmt.aprintf("  %s = %s", definition_signature(w, n, params, bindings, true), condition))
		condition = n
	}
	w.memo[id] = condition
	return condition
}

@(private)
is_action :: proc(w: ^Defined_Walk, e: Quint_Object, scope: ^Scope, depth := 0) -> bool {
	if depth > 256 {bad_form(w, "action nesting exceeds 256"); return false}
	switch qstr(e, "kind") {
	case "name", "app":
		id := reference(w, e)
		if id != "" {
			if b, found := binding_for(scope, id); found {return b.action}
			return qstr(w.ir.declarations[id].node, "qualifier") == "action" ||
				qstr(qobj(w.ir.table, ir_id(e)), "qualifier") == "action"
		}
		switch qstr(e, "opcode") {
		case "assign": return true
		case "actionAll", "actionAny", "ite", "matchVariant":
			for a in qarray(e, "args") {
				if is_action(w, a.(Quint_Object) or_else nil, scope, depth+1) {return true}
			}
		}
	case "let":
		local := qobj(e, "opdef")
		return qstr(local, "qualifier") == "nondet" || is_action(w, qobj(e, "expr"), scope, depth+1)
	case "lambda":
		return is_action(w, qobj(e, "expr"), scope, depth+1)
	}
	return false
}

@(private)
match_case :: proc(w: ^Defined_Walk, label_node, lambda: Quint_Object) -> (head: string, params: []Binding) {
	if issue := ir_expr_shape(label_node); issue != "" {return bad_form(w, issue), nil}
	label := qstr(label_node, "value")
	if qstr(label_node, "kind") != "str" || !quint_identifier(label) {return bad_form(w, "invalid match label"), nil}
	arguments, problem := ir_parameters(lambda)
	if problem != "" {return bad_form(w, problem), nil}
	if len(arguments) > 1 || has_operator_parameter(w, arguments) {return bad_form(w, "unsupported match parameters"), nil}
	params = bind_parameters(w, arguments)
	if label == "_" || len(params) == 0 || qstr(arguments[0], "name") == "_" {
		return fmt.aprintf("| %s => ", label), params
	}
	return fmt.aprintf("| %s(%s) => ", label, params[0].value), params
}

@(private)
expression_text :: proc(w: ^Defined_Walk, e: Quint_Object, env: ^Scope) -> string {
	if !enter_walk(w) {return ""}
	defer w.depth -= 1
	switch kind := qstr(e, "kind"); kind {
	case "int":
		value := qnum(e, "value")
		if strings.has_prefix(value, "-") {return fmt.aprintf("(%s)", value)}
		return value
	case "str":
		text, ok := quint_literal(qstr(e, "value"))
		if !ok {return bad_form(w, "unrepresentable Quint string")}
		return text
	case "bool": return "true" if (e["value"].(bool) or_else false) else "false"
	case "name", "app":
		id := reference(w, e)
		name := qstr(e, "name") if kind == "name" else qstr(e, "opcode")
		if b, found := binding_for(env, id); found {
			if b.action {return bad_form(w, "action in a guard")}
			name = b.value
		} else if id != "" {
			if qstr(w.ir.declarations[id].node, "qualifier") == "action" {return bad_form(w, "action in a guard")}
			name = global_text(w, id)
		}
		if kind == "name" {return name}
		args := qarray(e, "args")
		if id == "" {
			switch name {
			case "assign", "oneOf": return bad_form(w, "action in a guard")
			case "actionAll": name = "and"
			case "actionAny": name = "or"
			case "matchVariant":
				head := expression_text(w, args[0].(Quint_Object), env)
				arms := make([dynamic]string)
				for i := 1; i+1 < len(args); i += 2 {
					label, lambda := args[i].(Quint_Object), args[i+1].(Quint_Object)
					prefix, bindings := match_case(w, label, lambda)
					scope := Scope{parent = env, items = bindings}
					append(&arms, fmt.aprintf("%s%s", prefix, expression_text(w, qobj(lambda, "expr"), &scope)))
				}
				return fmt.aprintf("match %s {{ %s }}", head, strings.join(arms[:], " "))
			}
		}
		rendered := make([]string, len(args))
		for arg, i in args {rendered[i] = expression_text(w, arg.(Quint_Object) or_else nil, env)}
		return call_text(name, rendered) if len(rendered) > 0 || id == "" else name
	case "lambda":
		params, problem := ir_parameters(e)
		if problem != "" {return bad_form(w, problem)}
		bindings := bind_parameters(w, params)
		names := make([]string, len(bindings))
		for b, i in bindings {names[i] = b.value}
		scope := Scope{parent = env, items = bindings}
		return fmt.aprintf("(%s) => %s", strings.join(names, ", "), expression_text(w, qobj(e, "expr"), &scope))
	case "let":
		local := qobj(e, "opdef")
		qual := qstr(local, "qualifier")
		if qual == "nondet" || qual == "action" {return bad_form(w, "action in a guard")}
		name := fresh(w, qstr(local, "name"))
		bindings := [1]Binding{{id = ir_id(local), value = name}}
		scope := Scope{parent = env, items = bindings[:]}
		body := expression_text(w, qobj(e, "expr"), &scope)
		return scoped(w, {{name = name, expr = qobj(local, "expr"), scope = env}}, body)
	}
	return bad_form(w, fmt.aprintf("cannot write %s", qstr(e, "kind")))
}

@(private)
local_definition :: proc(w: ^Defined_Walk, name: string, e: Quint_Object, env: ^Scope) -> string {
	if qstr(e, "kind") != "lambda" {
		return fmt.aprintf("val %s = %s", name, expression_text(w, e, env))
	}
	params, issue := ir_parameters(e)
	if issue != "" {return bad_form(w, issue)}
	bindings := bind_parameters(w, params)
	scope := Scope{parent = env, items = bindings}
	return fmt.aprintf("%s = %s", definition_signature(w, name, params, bindings, false),
		expression_text(w, qobj(e, "expr"), &scope))
}

@(private)
contains_identifier :: proc(source, name: string) -> bool {
	text := source
	word_byte :: proc(b: byte) -> bool {
		return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '_'
	}
	for text != "" {
		at := strings.index(text, name)
		if at < 0 {return false}
		end := at + len(name)
		if (at == 0 || !word_byte(text[at-1])) && (end == len(text) || !word_byte(text[end])) {return true}
		text = text[end:]
	}
	return false
}

@(private)
scoped :: proc(w: ^Defined_Walk, lines: []Local_Line, c: string) -> string {
	out := c
	for i := len(lines)-1; i >= 0; i -= 1 {
		line := lines[i]
		if out == "" || !contains_identifier(out, line.name) {continue}
		definition := line.text
		if definition == "" {definition = local_definition(w, line.name, line.expr, line.scope)}
		out = fmt.aprintf("{{ %s\n%s }}", definition, out)
	}
	return out
}

@(private)
bind_local :: proc(w: ^Defined_Walk, id, name: string, e: Quint_Object, env: ^Scope, action := false) -> (Binding, []Local_Line) {
	body := e
	params: []Quint_Object
	operator := qstr(e, "kind") == "lambda"
	if operator {
		issue: string
		params, issue = ir_parameters(e)
		if issue != "" {bad_form(w, issue); return {}, nil}
		if has_operator_parameter(w, params) {bad_form(w, "local operator with an operator parameter"); return {}, nil}
		body = qobj(e, "expr")
	}
	bindings := bind_parameters(w, params)
	scope := Scope{parent = env, items = bindings}
	condition := condition_of(w, body, &scope)
	lines := make([dynamic]Local_Line)
	append(&lines, Local_Line{name = name, expr = e, scope = env})
	companion_name := ""
	if condition != "" {
		companion_name = fresh(w, "ok")
		append(&lines, Local_Line{name = companion_name,
			text = fmt.aprintf("%s = %s", definition_signature(w, companion_name, params, bindings, false), condition)})
	}
	return {id = id, value = name, condition = companion_name, operator = operator, action = action, arity = len(params)}, lines[:]
}

@(private)
resolve_operator :: proc(w: ^Defined_Walk, e: Quint_Object, env: ^Scope) -> Binding {
	if issue := ir_expr_shape(e); issue != "" {bad_form(w, issue); return {}}
	if qstr(e, "kind") != "name" {
		bad_form(w, fmt.aprintf("operator given as %s", qstr(e, "kind")))
		return {}
	}
	id := reference(w, e)
	if b, found := binding_for(env, id); found && b.operator && !b.action {return b}
	decl := w.ir.declarations[id].node
	expr := qobj(decl, "expr")
	if qstr(decl, "kind") == "def" && qstr(decl, "qualifier") != "action" && qstr(expr, "kind") == "lambda" {
		params, issue := ir_parameters(expr)
		if issue != "" {bad_form(w, issue); return {}}
		if !has_operator_parameter(w, params) {
			return {id = id, value = global_text(w, id), condition = companion(w, id), operator = true, arity = len(params)}
		}
	}
	bad_form(w, fmt.aprintf("operator given as %s", qstr(e, "name")))
	return {}
}

@(private)
operator_at :: proc(w: ^Defined_Walk, operator: Quint_Object, args: []string, env: ^Scope, expression := false) -> string {
	if qstr(operator, "kind") != "lambda" {
		binding := resolve_operator(w, operator, env)
		if !binding.operator {return ""}
		if binding.arity != len(args) {return bad_form(w, "wrong number of operator parameters")}
		target := binding.value if expression else binding.condition
		return call_text(target, args) if target != "" else ""
	}
	params, issue := ir_parameters(operator)
	if issue != "" {return bad_form(w, issue)}
	if len(params) != len(args) || has_operator_parameter(w, params) {
		return bad_form(w, "unsupported operator parameters")
	}
	bindings := make([]Binding, len(params))
	for p, i in params {bindings[i] = {id = ir_id(p), value = args[i]}}
	scope := Scope{parent = env, items = bindings}
	body := qobj(operator, "expr")
	if expression {return expression_text(w, body, &scope)}
	return condition_of(w, body, &scope)
}

@(private)
inline_higher :: proc(w: ^Defined_Walk, id: string, decl: Quint_Object, args: []Quint_JSON, env: ^Scope, params: []Quint_Object) -> string {
	name := qstr(decl, "name")
	if !is_qualifier(qstr(decl, "qualifier")) {return bad_form(w, fmt.aprintf("%s %s", qstr(decl, "qualifier"), name))}
	bindings := make([]Binding, len(params))
	lines := make([dynamic]Local_Line)
	conditions := make([dynamic]string)
	for p, i in params {
		arg := args[i].(Quint_Object) or_else nil
		n := fresh(w, qstr(p, "name"))
		pid := ir_id(p)
		if operator_parameter(w, p) {
			if qstr(arg, "kind") == "lambda" {
				b, local := bind_local(w, pid, n, arg, env)
				bindings[i] = b
				append(&lines, ..local)
			} else {
				bindings[i] = resolve_operator(w, arg, env)
				bindings[i].id = pid
			}
		} else {
			append(&conditions, condition_of(w, arg, env))
			bindings[i] = {id = pid, value = n}
			append(&lines, Local_Line{name = n, expr = arg, scope = env})
		}
	}
	if w.visiting[id] {return bad_form(w, fmt.aprintf("recursive definition %s", name))}
	w.visiting[id] = true
	defer delete_key(&w.visiting, id)
	scope := Scope{items = bindings}
	old := w.location
	w.location = name
	c := condition_of(w, qobj(qobj(decl, "expr"), "expr"), &scope)
	w.location = old
	append(&conditions, scoped(w, lines[:], c))
	return conj(..conditions[:])
}

@(private)
arguments_condition :: proc(w: ^Defined_Walk, args: []Quint_JSON, env: ^Scope) -> string {
	parts := make([]string, len(args))
	for a, i in args {parts[i] = condition_of(w, a.(Quint_Object) or_else nil, env)}
	return conj(..parts)
}

@(private)
named_call :: proc(w: ^Defined_Walk, id: string, e: Quint_Object, args: []Quint_JSON, env: ^Scope) -> string {
	binding, found := binding_for(env, id)
	if !found {
		decl := w.ir.declarations[id].node
		expr := qobj(decl, "expr")
		if qstr(decl, "kind") != "def" {return bad_form(w, fmt.aprintf("call of %s", qstr(e, "opcode")))}
		if qstr(expr, "kind") != "lambda" {
			if len(args) == 0 && qstr(type_for(w, id), "kind") != "oper" {return companion(w, id)}
			return bad_form(w, fmt.aprintf("operator alias %s", qstr(e, "opcode")))
		}
		params, issue := ir_parameters(expr)
		if issue != "" {return bad_form(w, issue)}
		if len(params) != len(args) {return bad_form(w, fmt.aprintf("wrong number of arguments of %s", qstr(e, "opcode")))}
		if has_operator_parameter(w, params) {return inline_higher(w, id, decl, args, env, params)}
		binding = {operator = true, condition = companion(w, id), arity = len(params)}
	}
	if (!binding.operator && len(args) != 0) || len(args) != binding.arity {
		return bad_form(w, fmt.aprintf("wrong number of arguments of %s", qstr(e, "opcode")))
	}
	base := arguments_condition(w, args, env)
	if binding.condition == "" {return base}
	if !binding.operator {return conj(base, binding.condition)}
	texts := make([]string, len(args))
	for a, i in args {texts[i] = expression_text(w, a.(Quint_Object) or_else nil, env)}
	return conj(base, call_text(binding.condition, texts))
}

@(private)
partial_condition :: proc(w: ^Defined_Walk, op: string, args: []Quint_JSON, env: ^Scope) -> string {
	condition := arguments_condition(w, args, env)
	if w.problem != "" {return ""}
	literal := ""
	if len(args) > 1 {
		b := args[1].(Quint_Object)
		if qstr(b, "kind") == "int" {literal = qnum(b, "value")}
	}
	if (op == "idiv" || op == "imod") && literal != "" && literal != "0" && literal != "-0" {return condition}
	if op == "ipow" && literal != "" && literal != "0" && !strings.has_prefix(literal, "-") {return condition}
	a := expression_text(w, args[0].(Quint_Object), env)
	b := ""
	if len(args) > 1 {b = expression_text(w, args[1].(Quint_Object), env)}
	extra: string
	switch op {
	case "get", "set": extra = fmt.aprintf("in(%s, keys(%s))", b, a)
	case "nth", "replaceAt":
		lower := fmt.aprintf("ilte(0, %s)", b) if literal == "" || strings.has_prefix(literal, "-") else ""
		extra = conj(lower, fmt.aprintf("ilt(%s, length(%s))", b, a))
	case "head", "tail": extra = fmt.aprintf("ilt(0, length(%s))", a)
	case "slice":
		c := expression_text(w, args[2].(Quint_Object), env)
		extra = fmt.aprintf("and(ilte(0, %s), ilte(%s, %s), ilte(%s, length(%s)))", b, b, c, c, a)
	case "idiv", "imod": extra = fmt.aprintf("neq(%s, 0)", b)
	case "ipow": extra = fmt.aprintf("or(ilt(0, %s), and(eq(%s, 0), neq(%s, 0)))", b, b, a)
	case "assert": extra = a
	case "setToMap":
		p := fresh(w, "pair")
		extra = fmt.aprintf("eq(size(map(%s, %s => item(%s, 1))), size(%s))", a, p, p, a)
	case: return bad_form(w, fmt.aprintf("operator %s", op))
	}
	record_use(w, op)
	return conj(condition, extra)
}

@(private)
record_use :: proc(w: ^Defined_Walk, op: string) {
	use := fmt.aprintf("%s in %s", op, w.location)
	if !slice.contains(w.uses[:], use) {append(&w.uses, use)}
}

@(private)
condition_of :: proc(w: ^Defined_Walk, e: Quint_Object, env: ^Scope) -> string {
	if !enter_walk(w) {return ""}
	defer w.depth -= 1
	if issue := ir_expr_shape(e); issue != "" {return bad_form(w, issue)}
	kind := qstr(e, "kind")
	switch kind {
	case "int", "bool": return ""
	case "str":
		if strings.contains_any(qstr(e, "value"), "\"\r\n") {return bad_form(w, "unrepresentable Quint string")}
		return ""
	case "name":
		name, id := qstr(e, "name"), reference(w, e)
		if id == "" {
			if name == "Int" || name == "Nat" || name == "Bool" {return ""}
			return bad_form(w, fmt.aprintf("name %s", name))
		}
		if b, found := binding_for(env, id); found {
			if b.operator {return bad_form(w, "operator as a value")}
			return b.condition
		}
		decl := w.ir.declarations[id].node
		switch qstr(decl, "kind") {
		case "var": return ""
		case "def":
			if qstr(qobj(decl, "expr"), "kind") == "lambda" || qstr(type_for(w, id), "kind") == "oper" {
				return bad_form(w, "operator as a value")
			}
			return companion(w, id)
		}
		return bad_form(w, fmt.aprintf("name %s", name))
	case "let":
		local := qobj(e, "opdef")
		if ir_id(local) == "" {return bad_form(w, "invalid local definition ID")}
		if issue := ir_decl_shape(local, true); issue != "" {return bad_form(w, issue)}
		x := qobj(local, "expr")
		body := qobj(e, "expr")
		qualifier := qstr(local, "qualifier")
		id, name := ir_id(local), fresh(w, qstr(local, "name"))
		if qualifier == "nondet" {
			if issue := ir_expr_shape(x); issue != "" {return bad_form(w, issue)}
			args := qarray(x, "args")
			if qstr(x, "kind") != "app" || qstr(x, "opcode") != "oneOf" || reference(w, x) != "" || len(args) != 1 {
				return bad_form(w, "nondet without oneOf")
			}
			domain := args[0].(Quint_Object) or_else nil
			base := condition_of(w, domain, env)
			bindings := [1]Binding{{id = id, value = name}}
			scope := Scope{parent = env, items = bindings[:]}
			c := condition_of(w, body, &scope)
			if c == "" {return base}
			return conj(base, fmt.aprintf("forall(%s, %s => %s)", expression_text(w, domain, env), name, c))
		}
		if !is_qualifier(qualifier, true) {return bad_form(w, fmt.aprintf("local %s", qualifier))}
		b, lines := bind_local(w, id, name, x, env, qualifier == "action")
		bindings := [1]Binding{b}
		scope := Scope{parent = env, items = bindings[:]}
		return scoped(w, lines, condition_of(w, body, &scope))
	case "app":
		return application_condition(w, e, env)
	case "lambda": return bad_form(w, "operator value")
	}
	return bad_form(w, fmt.aprintf("node %s", kind))
}

@(private)
application_condition :: proc(w: ^Defined_Walk, e: Quint_Object, env: ^Scope) -> string {
	op, args := qstr(e, "opcode"), qarray(e, "args")
	if id := reference(w, e); id != "" {return named_call(w, id, e, args[:], env)}
	kind, valid := ir_operator(op, args[:])
	if kind == .Unknown {return bad_form(w, fmt.aprintf("operator %s", op))}
	if !valid {return bad_form(w, fmt.aprintf("unsupported arguments of %s", op))}
	switch kind {
	case .Total, .Any:
		return arguments_condition(w, args[:], env)
	case .And, .Or, .All:
		// Visit in evaluation order, then construct the nested guards inside out.
		parts := make([]string, len(args))
		for x, i in args {parts[i] = condition_of(w, x.(Quint_Object) or_else nil, env)}
		c: string
		for i := len(args)-1; i >= 0; i -= 1 {
			x := args[i].(Quint_Object) or_else nil
			if c != "" {
				if kind == .All && is_action(w, x, env) {
					// An assignment alone has no guard to contribute.
					if qstr(x, "opcode") != "assign" {
						name := qstr(x, "name") if qstr(x, "kind") == "name" else qstr(x, "opcode")
						if name == "" {name = qstr(x, "kind")}
						if !slice.contains(w.opaque_guards[:], name) {append(&w.opaque_guards, name)}
					}
				} else {
					c = fmt.aprintf("%s(%s, %s)", "or" if kind == .Or else "implies", expression_text(w, x, env), c)
				}
			}
			c = conj(parts[i], c)
		}
		return c
	case .Implies, .If:
		guard := args[0].(Quint_Object) or_else nil
		base := condition_of(w, guard, env)
		yes := condition_of(w, args[1].(Quint_Object) or_else nil, env)
		if kind == .Implies {
			if yes == "" {return base}
			return conj(base, fmt.aprintf("implies(%s, %s)", expression_text(w, guard, env), yes))
		}
		no := condition_of(w, args[2].(Quint_Object) or_else nil, env)
		if yes == "" && no == "" {return base}
		return conj(base, fmt.aprintf("ite(%s, %s, %s)", expression_text(w, guard, env), given(yes), given(no)))
	case .Assign:
		lhs := args[0].(Quint_Object) or_else nil
		if issue := ir_expr_shape(lhs); issue != "" {return bad_form(w, issue)}
		if qstr(lhs, "kind") != "name" || qstr(w.ir.declarations[reference(w, lhs)].node, "kind") != "var" {
			return bad_form(w, "assignment target is not a variable")
		}
		return condition_of(w, args[1].(Quint_Object) or_else nil, env)
	case .Match:
		value := args[0].(Quint_Object) or_else nil
		base := condition_of(w, value, env)
		arms := make([dynamic]string)
		has_condition := false
		for i := 1; i+1 < len(args); i += 2 {
			label := args[i].(Quint_Object) or_else nil
			lambda := args[i+1].(Quint_Object) or_else nil
			prefix, params := match_case(w, label, lambda)
			scope := Scope{parent = env, items = params}
			c := condition_of(w, qobj(lambda, "expr"), &scope)
			has_condition = has_condition || c != ""
			append(&arms, fmt.aprintf("%s%s", prefix, given(c)))
		}
		if !has_condition {return base}
		return conj(base, fmt.aprintf("match %s {{ %s }}", expression_text(w, value, env), strings.join(arms[:], " ")))
	case .Collection, .Select:
		collection, f := args[0].(Quint_Object) or_else nil, args[1].(Quint_Object) or_else nil
		base := condition_of(w, collection, env)
		n := fresh(w, "element")
		c := operator_at(w, f, {n}, env)
		if c == "" {return base}
		values := expression_text(w, collection, env)
		if kind == .Select {
			i := fresh(w, "index")
			return conj(base, fmt.aprintf("forall(indices(%s), %s => {{ val %s = nth(%s, %s)\n%s }})", values, i, n, values, i, c))
		}
		return conj(base, fmt.aprintf("forall(%s, %s => %s)", values, n, c))
	case .Fold:
		if op == "fold" {w.set_fold = true}
		base := arguments_condition(w, args[:2], env)
		f := args[2].(Quint_Object) or_else nil
		x, y := fresh(w, "x"), fresh(w, "y")
		c := operator_at(w, f, {x, y}, env)
		if c == "" {return base}
		p, z := fresh(w, "pair"), fresh(w, "defined")
		acc, element := x, y
		sig := fmt.aprintf("%s, %s", p, element)
		if op == "foldr" {
			acc, element = y, x
			sig = fmt.aprintf("%s, %s", element, p)
		}
		values := expression_text(w, args[0].(Quint_Object), env)
		start := expression_text(w, args[1].(Quint_Object), env)
		next := operator_at(w, f, {x, y}, env, true)
		return conj(base, fmt.aprintf("item(%s(%s, (true, %s), (%s) => {{ val %s = item(%s, 2)\nval %s = and(item(%s, 1), %s)\n(%s, ite(%s, %s, %s)) }}), 1)",
			op, values, start, sig, acc, p, z, p, c, z, z, next, acc))
	case .Set_By:
		base := arguments_condition(w, args[:2], env)
		m := expression_text(w, args[0].(Quint_Object) or_else nil, env)
		k := expression_text(w, args[1].(Quint_Object) or_else nil, env)
		record_use(w, op)
		membership := fmt.aprintf("in(%s, keys(%s))", k, m)
		n := fresh(w, "value")
		c := operator_at(w, args[2].(Quint_Object) or_else nil, {n}, env)
		if c == "" {return conj(base, membership)}
		return conj(base, membership, scoped(w, {{name = n, text = fmt.aprintf("val %s = get(%s, %s)", n, m, k)}}, c))
	case .Partial:
		return partial_condition(w, op, args[:], env)
	case .One_Of, .Unknown:
		return bad_form(w, fmt.aprintf("operator %s in this position", op))
	}
	return bad_form(w, fmt.aprintf("operator %s", op))
}

@(private)
is_selected_definition :: proc(node, decl: Quint_Object, action: bool) -> bool {
	qualifier := qstr(decl, "qualifier")
	return qstr(node, "kind") == "name" && qstr(decl, "kind") == "def" &&
		qstr(qobj(decl, "expr"), "kind") != "lambda" &&
		action == (qualifier == "action")
}

@(private)
selected_definition :: proc(w: ^Defined_Walk, node: Quint_Object, action: bool) -> string {
	if issue := ir_expr_shape(node); issue != "" {return bad_form(w, issue)}
	id := reference(w, node)
	decl := w.ir.declarations[id].node
	if !is_selected_definition(node, decl, action) {
		return bad_form(w, "expected a named definition")
	}
	return global_text(w, id)
}

// A simulator witness is allowed for models Veil cannot translate. Check
// just the compiled invariant selection before accepting the witness.
refute_definition :: proc(compiled, name: string) -> bool {
	root, ok := quint_json_parse(compiled)
	if !ok || !result_has_no_errors(root) {return false}
	main := qstr(root, "main")
	table := qobj(root, "table")
	args: Quint_Array
	for entry in qarray(root, "modules") {
		module := entry.(Quint_Object) or_else nil
		if qstr(module, "name") != main {continue}
		for value in qarray(module, "declarations") {
			decl := value.(Quint_Object) or_else nil
			if qstr(decl, "name") != "q::inv" {continue}
			expr := qobj(decl, "expr")
			if qstr(expr, "opcode") != "and" {return false}
			args = qarray(expr, "args")
			break
		}
	}
	if len(args) != 1 {return false}
	node := args[0].(Quint_Object) or_else nil
	if qstr(node, "name") != name {return false}
	id := ir_id(qobj(table, ir_id(node)))
	if id == "" {return false}
	for entry in qarray(root, "modules") {
		module := entry.(Quint_Object) or_else nil
		for value in qarray(module, "declarations") {
			decl := value.(Quint_Object) or_else nil
			if ir_id(decl) == id {
				return is_selected_definition(node, decl, false) && is_qualifier(qstr(decl, "qualifier"))
			}
		}
	}
	return false
}

@(private)
action_updates :: proc(ir: Quint_IR, name: string, init: bool) -> (updates: map[string]bool, problem: string) {
	selected := ir.selected[name]
	id := ir_id(qobj(ir.table, ir_id(selected)))
	effect := qobj(qobj(ir.effects, id), "effect")
	if qstr(effect, "kind") != "concrete" || !quint_array_field(effect, "components") {
		return nil, fmt.aprintf("missing or unsupported effects for %s", name[3:])
	}
	updates = make(map[string]bool)
	for value in qarray(effect, "components") {
		component := value.(Quint_Object) or_else nil
		kind := qstr(component, "kind")
		entity := qobj(component, "entity")
		if (kind != "read" && kind != "update") || qstr(entity, "kind") != "concrete" ||
		   !quint_array_field(entity, "stateVariables") {
			return nil, fmt.aprintf("unsupported %s effects for %s", kind, name[3:])
		}
		for entry in qarray(entity, "stateVariables") {
			variable_id := qnum(entry.(Quint_Object) or_else nil, "reference")
			variable := ir.declarations[variable_id].node
			if qstr(variable, "kind") != "var" {return nil, fmt.aprintf("unknown variable in %s effects", name[3:])}
			if kind == "update" {updates[variable_id] = true}
			if init && kind == "read" {return nil, fmt.aprintf("init reads %s", qstr(variable, "name"))}
		}
	}
	return
}

@(private)
action_coverage :: proc(ir: Quint_IR) -> string {
	init, init_problem := action_updates(ir, "q::init", true)
	if init_problem != "" {return init_problem}
	step, step_problem := action_updates(ir, "q::step", false)
	if step_problem != "" {return step_problem}
	seen := make(map[string]bool)
	pending := make([dynamic]string)
	append(&pending, ir.main)
	for index := 0; index < len(pending); index += 1 {
		module := pending[index]
		if seen[module] {continue}
		seen[module] = true
		for value in ir.modules[module] {
			decl := value.(Quint_Object)
			switch qstr(decl, "kind") {
			case "import", "export": append(&pending, qstr(decl, "protoName"))
			case "var":
				id, name := ir_id(decl), qstr(decl, "name")
				if !init[id] {return fmt.aprintf("init does not assign %s (module %s)", name, module)}
				if !step[id] {return fmt.aprintf("step does not assign %s (module %s)", name, module)}
			}
		}
	}
	return ""
}

// The caller supplies an import path to the exact source used for compilation.
wrapper :: proc(compiled: string, request: Request, source: string, opaque_guards: ^[]string = nil, set_fold: ^bool = nil) -> (text: string, uses: []string, problem: string) {
	ir, issue := ir_read(compiled)
	if issue != "" {return "", nil, issue}
	if ir.main == "raven_check" {return "", nil, "module name raven_check is reserved"}
	// Quint preserves the spelling of --invariant A,B in its metadata
	// even though q::inv contains one argument per invariant.
	compiled_names := make([dynamic]string)
	for value in ir.invariants {
		entry, valid := value.(string)
		if !valid {return "", nil, "invalid compiled invariant name"}
		append(&compiled_names, ..strings.split(entry, ","))
	}
	if len(compiled_names) != len(request.invariants) {return "", nil, "wrong number of compiled invariants"}
	for name, i in request.invariants {
		if compiled_names[i] != name {return "", nil, "compiled invariant names do not match the request"}
	}
	w := Defined_Walk{ir = ir, memo = make(map[string]string), visiting = make(map[string]bool)}
	append(&w.modules, ir.main)
	w.location = "init"
	init := selected_definition(&w, ir.selected["q::init"], true)
	w.location = "step"
	step := selected_definition(&w, ir.selected["q::step"], true)
	w.location = "q::inv"
	inv := ir.selected["q::inv"]
	if shape := ir_expr_shape(inv); shape != "" {bad_form(&w, shape)}
	args := qarray(inv, "args")
	if qstr(inv, "kind") != "app" || qstr(inv, "opcode") != "and" || reference(&w, inv) != "" ||
	   len(args) != len(request.invariants) {
		bad_form(&w, "unexpected compiled invariants")
	}
	if w.problem != "" {return "", nil, w.problem}
	w.location = "init"
	init_condition := condition_of(&w, ir.selected["q::init"], nil)
	w.location = "step"
	step_condition := condition_of(&w, ir.selected["q::step"], nil)
	conditions := make([]string, len(args)+2)
	conditions[0], conditions[1] = init_condition, step_condition
	properties := make([]string, len(args))
	for arg, i in args {
		w.location = request.invariants[i]
		e := arg.(Quint_Object) or_else nil
		if qstr(e, "name") != request.invariants[i] {
			return "", nil, fmt.aprintf("compiled invariant at position %d does not match %s", i+1, request.invariants[i])
		}
		properties[i] = selected_definition(&w, e, false)
		conditions[i+2] = condition_of(&w, e, nil)
	}
	if w.problem != "" {return "", nil, w.problem}
	if coverage_problem := action_coverage(ir); coverage_problem != "" {return "", nil, coverage_problem}
	source_literal, representable := quint_literal(source)
	if !representable {return "", nil, "unrepresentable Quint import path"}
	out := strings.builder_make()
	strings.write_string(&out, "module raven_check {\n")
	for module, index in w.modules {
		if module == "raven_check" {return "", nil, "module name raven_check is reserved"}
		fmt.sbprintf(&out, "  import %s as raven_m%d", module, index)
		if index == 0 {fmt.sbprintf(&out, " from %s", source_literal)}
		strings.write_byte(&out, '\n')
	}
	fmt.sbprintf(&out, "  action raven_init = %s\n  action raven_step = %s\n", init, step)
	for definition in w.definitions {fmt.sbprintf(&out, "%s\n", definition)}
	fmt.sbprintf(&out, "  val raven_defined = eq(%s, true)\n", given(conj(..conditions)))
	for p, i in properties {
		guard := given(conj(init_condition, conditions[i+2]))
		fmt.sbprintf(&out, "  val raven_inv%d = eq(implies(%s, %s), true)\n", i+1, guard, p)
	}
	strings.write_string(&out, "}\n")
	if opaque_guards != nil {opaque_guards^ = w.opaque_guards[:]}
	if set_fold != nil {set_fold^ = w.set_fold}
	return strings.to_string(out), w.uses[:], ""
}
