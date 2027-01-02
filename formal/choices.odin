package formal

import "core:fmt"
import "core:strconv"
import "core:strings"

LARGE_CHOICES :: u64(1_000)
RETRIED_BELOW :: u64(100)

Choices :: struct {
	product: u64,
	sizes: string,
	open: bool,       // The product includes an unknown factor or path.
	enabled: bool,    // The action cannot return false.
	certain: bool,    // This product is reached on every failing path.
	exhaustive: bool, // No encountered choice can omit alternatives.
	guard: Guard_Choices,
}

Guard_Choices :: struct {
	product: u64,
	sizes: string,
	location: string,
}

Probe_Answer :: enum {Undecided, Runs_On, Ended}

@(private = "file")
Choice_Reader :: struct {
	table: Quint_Object,
	retry_below: u64,
	remaining: int,
	visiting: [256]string,
	problem: string,
}

// The JSON and results live in the caller's arena.
step_choices :: proc(typechecked, main, step: string, retry_below := RETRIED_BELOW) -> (Choices, string) {
	root, ok := quint_json_parse(typechecked)
	if !ok || !quint_object_field(root, "table") {return {}, "unrecognized Quint typecheck output"}
	selected, fallback: Quint_Object
	matches := 0
	for item in qarray(root, "modules") {
		module := item.(Quint_Object) or_else nil
		for declaration in qarray(module, "declarations") {
			definition := declaration.(Quint_Object) or_else nil
			if qstr(definition, "kind") != "def" || qstr(definition, "name") != step {continue}
			if qstr(module, "name") == main {selected = definition}
			fallback = definition
			matches += 1
		}
	}
	if selected == nil && matches == 1 {selected = fallback}
	if selected == nil {return {}, "cannot select the configured step"}
	reader := Choice_Reader{table = qobj(root, "table"), retry_below = retry_below, remaining = 50_000}
	expr := qobj(selected, "expr")
	result := choice_walk(&reader, expr, 0)
	if reader.problem == "" {
		scan := Guard_Reader{reader = Choice_Reader{table = reader.table, retry_below = retry_below, remaining = 50_000}}
		guard_walk(&scan, expr, step, 0, 0, 0, {})
		result.guard = scan.largest
		result.open ||= scan.unknown || scan.reader.problem != ""
	}
	return result, reader.problem
}

@(private = "file")
choice_node :: proc(raw: Quint_JSON) -> Quint_Object {
	return raw.(Quint_Object) or_else nil
}

@(private)
choice_multiply :: proc(a, b: u64) -> u64 {
	if b != 0 && a > max(u64) / b {return max(u64)}
	return a * b
}

// lifetime: the caller owns the reader and its borrowed typecheck JSON.
@(private = "file")
choice_visit :: proc(r: ^Choice_Reader, node: Quint_Object, depth: int) -> bool {
	if r.problem != "" {return false}
	if depth >= len(r.visiting) || r.remaining <= 0 {
		r.problem = "choice analysis exceeded its bounds"
		return false
	}
	id := ir_id(node)
	if id == "" {
		r.problem = "choice expression is missing a node id"
		return false
	}
	for ancestor in r.visiting[:depth] {
		if ancestor == id {
			r.problem = "recursive choice expression"
			return false
		}
	}
	r.visiting[depth] = id
	r.remaining -= 1
	return true
}

// lifetime: the caller owns the reader and its borrowed typecheck JSON.
@(private = "file")
choice_size :: proc(r: ^Choice_Reader, node: Quint_Object, depth: int) -> (u64, bool) {
	if !choice_visit(r, node, depth) {return 0, false}
	switch qstr(node, "kind") {
	case "name":
		definition := choice_node(r.table[ir_id(node)])
		if definition == nil && qstr(node, "name") == "Bool" {return 2, true}
		qualifier := qstr(definition, "qualifier")
		if qualifier == "val" || qualifier == "pureval" || qualifier == "pure val" {
			return choice_size(r, qobj(definition, "expr"), depth + 1)
		}
	case "app":
		args := qarray(node, "args")
		switch qstr(node, "opcode") {
		case "Set":
			// Only literals have a known cardinality here. Count equal literals once.
			if len(args) > 1024 {return 0, false}
			count: u64
			for raw, i in args {
				item := choice_node(raw)
				kind := qstr(item, "kind")
				if kind != "int" && kind != "str" && kind != "bool" {return 0, false}
				duplicate := false
				for earlier in args[:i] {
					other := choice_node(earlier)
					if qstr(other, "kind") != kind {continue}
					switch kind {
					case "int": duplicate = qnum(other, "value") == qnum(item, "value")
					case "str": duplicate = qstr(other, "value") == qstr(item, "value")
					case "bool": duplicate = (other["value"].(bool) or_else false) == (item["value"].(bool) or_else false)
					}
					if duplicate {break}
				}
				if !duplicate {count += 1}
			}
			return count, true
		case "to":
			if len(args) != 2 {return 0, false}
			a, b := choice_node(args[0]), choice_node(args[1])
			if qstr(a, "kind") != "int" || qstr(b, "kind") != "int" {return 0, false}
			low, low_ok := strconv.parse_i64(qnum(a, "value"), 10)
			high, high_ok := strconv.parse_i64(qnum(b, "value"), 10)
			if !low_ok || !high_ok {return 0, false}
			if high < low {return 0, true}
			sign_bit :: u64(1) << 63
			distance := (u64(high) ~ sign_bit) - (u64(low) ~ sign_bit)
			return distance + 1 if distance < max(u64) else distance, true
		case "tuples":
			size := u64(1)
			for arg in args {
				factor, known := choice_size(r, choice_node(arg), depth + 1)
				if !known {return 0, false}
				size = choice_multiply(size, factor)
			}
			return size, true
		}
	}
	return 0, false
}

// lifetime: the caller owns the reader and its borrowed typecheck JSON.
@(private = "file")
choice_walk :: proc(r: ^Choice_Reader, node: Quint_Object, depth: int) -> Choices {
	result := Choices{product = 1, certain = true, exhaustive = true}
	if !choice_visit(r, node, depth) {return result}
	switch qstr(node, "kind") {
	case "let":
		definition := qobj(node, "opdef")
		result = choice_walk(r, qobj(node, "expr"), depth + 1)
		if qstr(definition, "qualifier") != "nondet" {return result}
		value := qobj(definition, "expr")
		args := qarray(value, "args")
		if qstr(value, "opcode") != "oneOf" || len(args) != 1 {
			result.open, result.enabled, result.exhaustive = true, false, false
			return result
		}
		size, known := choice_size(r, choice_node(args[0]), depth + 1)
		if !known {
			result.open, result.enabled, result.exhaustive = true, false, false
		} else if size == 0 {
			return Choices{product = 1, exhaustive = false}
		} else if size > 1 && size >= r.retry_below {
			result.exhaustive = false
		} else if size > 1 {
			result.product = choice_multiply(size, result.product)
			result.sizes = fmt.aprint(size) if result.sizes == "" else fmt.aprintf("%d x %s", size, result.sizes)
		}
		return result
	case "name", "app":
		definition := choice_node(r.table[ir_id(node)])
		args := qarray(node, "args")
		if qstr(definition, "kind") == "def" {
			qualifier := qstr(definition, "qualifier")
			if qualifier != "nondet" {
				expr := qobj(definition, "expr")
				if qstr(expr, "kind") == "lambda" {expr = qobj(expr, "expr")}
				result = choice_walk(r, expr, depth + 1)
				for arg in args {
					result = choice_opaque(result, choice_walk(r, choice_node(arg), depth + 1))
				}
				return result
			}
		}
		switch qstr(node, "opcode") {
		case "assign":
			result.enabled = len(args) == 2
			if result.enabled {result = choice_opaque(result, choice_walk(r, choice_node(args[1]), depth + 1))}
		case "actionAll":
			reachable := true
			for arg in args {
				child := choice_walk(r, choice_node(arg), depth + 1)
				// Only the prefix up to the first guard is guaranteed to run.
				// A later choice can still make a probe's early end inconclusive.
				result.exhaustive &&= child.exhaustive
				result.open ||= child.open
				if !child.enabled {
					if reachable {
						result.product, result.sizes, result.certain = child.product, child.sizes, child.certain
					} else {
						result.certain = false
					}
					reachable = false
				}
			}
			result.enabled = reachable
		case "actionAny":
			result = choice_branches(r, args[:], depth, true)
		case "ite":
			if len(args) == 3 {
				result = choice_branches(r, args[1:], depth, false)
				result = choice_opaque(result, choice_walk(r, choice_node(args[0]), depth + 1))
			}
		case "matchVariant":
			if len(args) >= 3 && len(args) % 2 == 1 {
				result.enabled = true
				for i := 2; i < len(args); i += 2 {
					child := choice_walk(r, qobj(choice_node(args[i]), "expr"), depth + 1)
					result = choice_merge(result, child, i == 2, false)
				}
				result = choice_opaque(result, choice_walk(r, choice_node(args[0]), depth + 1))
			}
		case:
			for arg in args {
				result = choice_opaque(result, choice_walk(r, choice_node(arg), depth + 1))
			}
		}
	case "lambda":
		result = choice_opaque(result, choice_walk(r, qobj(node, "expr"), depth + 1))
	case "bool":
		result.enabled = node["value"].(bool) or_else false
	}
	return result
}

@(private = "file")
choice_opaque :: proc(parent, operand: Choices) -> Choices {
	result := parent
	result.open ||= operand.open || operand.product > 1
	result.exhaustive &&= operand.exhaustive && operand.product == 1
	return result
}

@(private = "file")
choice_merge :: proc(previous, child: Choices, first, any_branch: bool) -> Choices {
	if first {return child}
	result := child if child.product > previous.product else previous
	result.open = previous.open || child.open
	result.exhaustive = previous.exhaustive && child.exhaustive
	result.certain = previous.certain && child.certain && previous.sizes == child.sizes
	result.enabled = previous.enabled || child.enabled if any_branch else previous.enabled && child.enabled
	return result
}

// lifetime: the caller owns the reader and the arguments borrowed from typecheck JSON.
@(private = "file")
choice_branches :: proc(r: ^Choice_Reader, args: []Quint_JSON, depth: int, any_branch: bool) -> Choices {
	result := Choices{product = 1, certain = true, exhaustive = true}
	for arg, i in args {
		result = choice_merge(result, choice_walk(r, choice_node(arg), depth + 1), i == 0, any_branch)
	}
	return result
}

choices_text :: proc(c: Choices) -> string {
	base := fmt.aprintf("%d %d %d %d %d\n%s\n", c.product, int(c.open), int(c.enabled), int(c.certain), int(c.exhaustive), c.sizes)
	if c.guard.product <= 1 {return base}
	return fmt.aprintf("%s%d\n%s\n%s\n", base, c.guard.product, c.guard.sizes, c.guard.location)
}

// The returned sizes borrow the report text.
choices_parse :: proc(text: string) -> (Choices, bool) {
	rest := text
	header, ok := strings.split_iterator(&rest, "\n")
	sizes, has_sizes := strings.split_iterator(&rest, "\n")
	if !ok || !has_sizes {return {}, false}
	token, _ := strings.split_iterator(&header, " ")
	product, product_ok := strconv.parse_u64(token, 10)
	flags: [4]bool
	for &flag in flags {
		value, present := strings.split_iterator(&header, " ")
		if !present || (value != "0" && value != "1") {return {}, false}
		flag = value == "1"
	}
	if !product_ok || header != "" || !choice_factors_match(sizes, product) {return {}, false}
	result := Choices{product = product, sizes = sizes, open = flags[0], enabled = flags[1],
		certain = flags[2], exhaustive = flags[3]}
	if rest == "" {return result, true}
	guard_number, _ := strings.split_iterator(&rest, "\n")
	guard_product, parsed := strconv.parse_u64(guard_number, 10)
	guard_sizes, _ := strings.split_iterator(&rest, "\n")
	location, has_location := strings.split_iterator(&rest, "\n")
	if !parsed || guard_product <= 1 || !choice_factors_match(guard_sizes, guard_product) ||
	   !has_location || location == "" || rest != "" {
		return {}, false
	}
	result.guard = {guard_product, guard_sizes, location}
	return result, true
}

@(private = "file")
choice_factors_match :: proc(sizes: string, product: u64) -> bool {
	factors := sizes
	calculated := u64(1)
	for factor in strings.split_iterator(&factors, " x ") {
		if factor == "" && sizes == "" {break}
		size, parsed := strconv.parse_u64(factor, 10)
		if !parsed || size < 2 {return false}
		calculated = choice_multiply(calculated, size)
	}
	return calculated == product
}

probe_answer :: proc(text: string, steps: int) -> (Probe_Answer, int) {
	prefix :: "Trace length statistics: max="
	rest := text
	stats := ""
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, prefix) {stats = line[len(prefix):]}
	}
	longest, separated := strings.split_iterator(&stats, ", min=")
	shortest, _ := strings.split_iterator(&stats, ",")
	lo, lo_ok := strconv.parse_int(shortest, 10)
	hi, hi_ok := strconv.parse_int(longest, 10)
	if !separated || !lo_ok || !hi_ok || lo != hi || lo <= 0 {return .Undecided, 0}
	taken := lo - 1
	if taken < steps {return .Ended, taken}
	if taken == steps {return .Runs_On, taken}
	return .Undecided, 0
}

@(private = "file")
Guard_Reads :: [256]bool

@(private = "file")
Guard_Reader :: struct {
	reader: Choice_Reader,
	choices: [256]struct {id: string, factor: u64},
	largest: Guard_Choices,
	unknown: bool,
}

// lifetime: the step analysis owns r and the JSON nodes used by this walk.
@(private = "file")
guard_walk :: proc(r: ^Guard_Reader, node: Quint_Object, action: string, conjunct, count, depth: int, controlling: Guard_Reads) {
	if !choice_visit(&r.reader, node, depth) {return}
	kind, opcode := qstr(node, "kind"), qstr(node, "opcode")
	args := qarray(node, "args")
	controls := controlling
	if kind == "let" {
		definition := qobj(node, "opdef")
		if qstr(definition, "qualifier") == "nondet" {
			value := qobj(definition, "expr")
			domains := qarray(value, "args")
			size: u64
			known := false
			if qstr(value, "opcode") == "oneOf" && len(domains) == 1 {
				size, known = choice_size(&r.reader, choice_node(domains[0]), depth + 1)
			}
			if !known {r.unknown = true; return}
			if size == 0 {return}
			id := ir_id(definition)
			if id == "" {r.unknown = true; return}
			r.choices[count] = {id, size if size < r.reader.retry_below else 1}
			guard_walk(r, qobj(node, "expr"), action, conjunct, count + 1, depth + 1, controls)
			return
		}
		guard_walk(r, qobj(node, "expr"), action, conjunct, count, depth + 1, controls)
		return
	}
	if kind == "app" || kind == "name" {
		definition := choice_node(r.reader.table[ir_id(node)])
		if qstr(definition, "kind") == "def" && qstr(definition, "qualifier") == "action" {
			for arg in args {
				if !guard_reads(r, choice_node(arg), count, depth + 1, &controls) {r.unknown = true; return}
			}
			body := qobj(definition, "expr")
			if qstr(body, "kind") == "lambda" {body = qobj(body, "expr")}
			guard_walk(r, body, qstr(definition, "name"), 0, count, depth + 1, controls)
			return
		}
	}
	switch opcode {
	case "actionAll", "actionAny":
		if opcode == "actionAny" && count > 0 && choice_walk(&r.reader, node, depth).enabled {
			// An enabled alternative prevents a retry of choices around the any.
			for i in 0..<count {controls[i] = true}
		}
		for arg, i in args {
			child := choice_node(arg)
			guard_walk(r, child, action, i + 1, count, depth + 1, controls)
			if opcode == "actionAll" && qstr(child, "kind") == "bool" &&
			   !(child["value"].(bool) or_else false) {break}
		}
	case "ite", "matchVariant":
		if len(args) < 3 {return}
		if !guard_reads(r, choice_node(args[0]), count, depth + 1, &controls) {r.unknown = true; return}
		if opcode == "ite" {
			for arg in args[1:] {guard_walk(r, choice_node(arg), action, conjunct, count, depth + 1, controls)}
		} else {
			for i := 2; i < len(args); i += 2 {
				guard_walk(r, qobj(choice_node(args[i]), "expr"), action, conjunct, count, depth + 1, controls)
			}
		}
	case "assign":
		return
	case:
		if count == 0 || choice_walk(&r.reader, node, depth).enabled {return}
		// This is a predicate in action position. Establish only its choice
		// dependencies. Whether the predicate rejects is a runtime question.
		if !guard_reads(r, node, count, depth, &controls) {r.unknown = true; return}
		product := u64(1)
		for pick, i in r.choices[:count] {
			if !controls[i] {product = choice_multiply(product, pick.factor)}
		}
		if product <= max(1, r.largest.product) {return}
		sizes := ""
		for pick, i in r.choices[:count] {
			if !controls[i] && pick.factor > 1 {
				sizes = fmt.aprint(pick.factor) if sizes == "" else fmt.aprintf("%s x %d", sizes, pick.factor)
			}
		}
		location := fmt.aprintf("%s (guard %s)", action, ir_id(node))
		if conjunct > 0 {location = fmt.aprintf("%s, branch/conjunct %d (guard %s)", action, conjunct, ir_id(node))}
		r.largest = {product, sizes, location}
	}
}

// lifetime: the step analysis owns r, and reads belongs to the current walk.
// Treat all actual arguments as reads, including arguments to user predicates.
@(private = "file")
guard_reads :: proc(r: ^Guard_Reader, node: Quint_Object, count, depth: int, reads: ^Guard_Reads) -> bool {
	if !choice_visit(&r.reader, node, depth) {return false}
	kind := qstr(node, "kind")
	switch kind {
	case "bool", "int", "str":
		return true
	case "lambda":
		return guard_reads(r, qobj(node, "expr"), count, depth + 1, reads)
	case "let":
		definition := qobj(node, "opdef")
		if qstr(definition, "qualifier") == "nondet" {return false}
		return guard_reads(r, qobj(node, "expr"), count, depth + 1, reads)
	case "app", "name":
		for arg in qarray(node, "args") {
			if !guard_reads(r, choice_node(arg), count, depth + 1, reads) {return false}
		}
		definition := choice_node(r.reader.table[ir_id(node)])
		switch qstr(definition, "kind") {
		case "var", "param":
			return true
		case "def":
			if qstr(definition, "qualifier") == "nondet" {
				for pick, i in r.choices[:count] {
					if pick.id == ir_id(definition) {reads[i] = true; return true}
				}
				return false
			}
			return guard_reads(r, qobj(definition, "expr"), count, depth + 1, reads)
		case:
			return kind == "app" && definition == nil
		}
	}
	return false
}
