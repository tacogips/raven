package formal

import "core:mem"
import "core:strings"

@(private)
Scope_Binding :: struct {
	word: string,
	after: int,
}

@(private)
Procedure_Body :: struct {
	isolated: bool,
	parameters, results: int,
}

@(private)
Program_Scopes :: struct {
	text: string,
	list: []Token,
	peer: []int,
	body: []Procedure_Body,
	local: []bool,
	bindings: [dynamic]Scope_Binding,
}

@(private)
procedure_body :: proc(s: Program_Scopes, i: int) -> (int, Procedure_Body) {
	list := s.list
	head := i+1
	if head < len(list) && list[head].quote {head += 1}
	if head >= len(list) {return -1, {}}
	if is_word(list[head], "{") {return head, {isolated = true, parameters = -1, results = -1}}
	if !is_word(list[head], "(") {return -1, {}}

	prev := i-1
	for prev >= 2 && identifier(list[prev]) && is_word(list[prev-1], "#") {prev -= 2}
	binds := prev >= 0 && !list[prev].quote && has({":", "=", "(", ",", "return"}, list[prev].text)
	result := Procedure_Body{isolated = true, parameters = -1, results = -1}
	if binds {result.parameters = head}
	header_end := s.peer[head]+1
	if header_end+1 < len(list) && is_word(list[header_end], "-") && is_word(list[header_end+1], ">") {
		header_end += 2
		if header_end < len(list) && is_word(list[header_end], "(") && binds {result.results = header_end}
	}
	constraint := false
	for j := header_end; j < len(list); j += 1 {
		token := list[j]
		if is_word(token, "{") {return j, result}
		if is_word(token, "(") || is_word(token, "[") {
			j = s.peer[j]
			continue
		}
		if is_word(token, "where") {constraint = true}
		if !token.quote && has({")", "]", "}", ";"}, token.text) {break}
		if !constraint && !token.quote && has({",", "=", ":"}, token.text) {break}
		// A procedure type can end before another declaration on the next line.
		if j > header_end && new_program_line(s, j) && program_can_end(list[j-1]) {break}
	}
	return -1, {}
}

@(private)
new_program_line :: proc(s: Program_Scopes, i: int) -> bool {
	prev := s.list[i-1]
	end := prev.start + len(prev.text) + (2 if prev.quote else 0)
	return end <= s.list[i].start && strings.contains_any(s.text[end:s.list[i].start], "\r\n")
}

@(private)
program_line_ends_statement :: proc(s: Program_Scopes, i: int) -> bool {
	next := s.list[i]
	return new_program_line(s, i) && program_can_end(s.list[i-1]) &&
	       (next.quote || !has({"else", "or_else", "or_return", "or_break", "or_continue",
	                           "+", "-", "*", "/", "%", "&", "|", "~", "<", ">", "=",
	                           ".", "(", "[", ",", "?"}, next.text))
}

@(private)
program_can_end :: proc(t: Token) -> bool {
	if t.quote {return true}
	if has({")", "]", "}", "?", "break", "continue", "fallthrough", "return"}, t.text) {return true}
	if len(t.text) == 0 || !word_byte(t.text[0], .Odin) {return false}
	return !has({"in", "not_in", "or_else", "or_return", "or_break", "or_continue", "if",
	             "else", "when", "for", "switch", "case", "do", "defer", "using", "proc",
	             "cast", "transmute", "auto_cast", "struct", "union", "enum", "distinct", "map"}, t.text)
}

@(private)
scope_names :: proc(s: ^Program_Scopes, first, last, after: int) -> mem.Allocator_Error {
	// lifetime: scan_program owns the tokens, marks and binding array.
	for j := first; j <= last; j += 2 {
		append(&s.bindings, Scope_Binding{s.list[j].text, after}) or_return
		s.local[j] = true
	}
	return nil
}

@(private)
parameter_names :: proc(s: ^Program_Scopes, open, after: int) -> mem.Allocator_Error {
	if open < 0 {return nil}
	group := open+1
	for j := group; j < s.peer[open]; j += 1 {
		if s.peer[j] > j {j = s.peer[j]; continue}
		if !declaration(s.list, j) {continue}
		if !is_word(s.list[j+1], ":") {
			first := j-1
			for first-1 > group && is_word(s.list[first-1], ",") && identifier(s.list[first-2]) {first -= 2}
			if first == group && identifier(s.list[first]) &&
			   (s.list[first].start == 0 || s.text[s.list[first].start-1] < 0x80) {
				scope_names(s, first, j-1, after) or_return
			}
		}
		// Skip the type and any initializer. Only a top-level comma can start another declaration.
		for j += 1; j < s.peer[open]; j += 1 {
			if s.peer[j] > j {j = s.peer[j]; continue}
			if is_word(s.list[j], ",") {break}
		}
		group = j+1
	}
	return nil
}

@(private)
statement_end :: proc(s: Program_Scopes, first, end: int) -> int {
	for j := first; j < end; j += 1 {
		t := s.list[j]
		if is_word(t, ";") {return j+1}
		if is_word(t, "case") || (j > first && program_line_ends_statement(s, j)) {
			return j
		}
		if s.peer[j] > j {j = s.peer[j]}
	}
	return end
}

@(private)
loop_body :: proc(s: Program_Scopes, start, end: int) -> (first, last, body: int) {
	first = start+1
	last = first
	list := s.list
	if first >= end || !identifier(list[first]) {return first, last, -1}
	if first+2 < end && is_word(list[first+1], ",") && identifier(list[first+2]) {last += 2}
	if last+1 >= end || !is_word(list[last+1], "in") {return first, last, -1}
	for j := last+2; j < end; j += 1 {
		if is_word(list[j], "do") || is_word(list[j], ";") ||
		   (new_program_line(s, j) && program_can_end(list[j-1]) && !is_word(list[j], "{")) {
			break
		}
		if is_word(list[j], "{") {
			next := s.peer[j]+1
			if next == end || is_word(list[next], ";") || is_word(list[next], "case") ||
			   (new_program_line(s, next) && !has({"{", "[", "(", ".", "do"}, list[next].text)) {
				return first, last, j
			}
			break
		}
		if s.peer[j] > j {j = s.peer[j]}
	}
	return first, last, -1
}

@(private)
scope_walk :: proc(s: ^Program_Scopes, start, end, visible: int, statements, fields, bind_here: bool, nesting: int) -> mem.Allocator_Error {
	// lifetime: scan_program owns the state through this recursive walk.
	if nesting > 128 {
		// Unrecognized deep nesting must never suppress a possible use.
		return nil
	}
	base := len(s.bindings)
	defer resize(&s.bindings, base)
	case_label := false
	statement_start := start
	loop_first, loop_last, loop_open := -1, -1, -1
	conditional := false

	for i := start; i < end; i += 1 {
		t := s.list[i]
		if statements && is_word(t, "case") {
			resize(&s.bindings, base)
			case_label = true
		}
		if case_label && is_word(t, ":") {
			statement_start = i+1
			case_label = false
		}

		if statements && !case_label && i > start && program_line_ends_statement(s^, i) {
			prev := s.peer[i-1]
			after_attribute := (prev > 0 && is_word(s.list[prev-1], "@")) ||
			                   (i >= 2 && is_word(s.list[i-2], "@"))
			if !after_attribute {statement_start = i}
		}
		if statements && i == statement_start {
			conditional = is_word(t, "when")
			if bind_here && is_word(t, "for") {
				loop_first, loop_last, loop_open = loop_body(s^, i, end)
			}
			if bind_here && identifier(t) {
				colon := i+1
				for colon+1 < end && is_word(s.list[colon], ",") && identifier(s.list[colon+1]) {colon += 2}
				if colon+2 < end && is_word(s.list[colon], ":") && is_word(s.list[colon+1], "=") {
					first := declaration_first(s.list, colon, s.text)
					if first == i {
						after := statement_end(s^, colon+2, end)
						scope_names(s, first, colon-1, after) or_return
					}
				}
			}
		}
		if fields && declaration(s.list, i) {
			first := declaration_first(s.list, i, s.text)
			if first >= start {
				for j := first; j < i; j += 2 {s.local[j] = true}
			}
		}
		if identifier(t) && !s.local[i] {
			for binding in s.bindings[visible:] {
				if binding.after <= i && binding.word == t.text {s.local[i] = true; break}
			}
		}

		if s.peer[i] > i {
			end_group := s.peer[i]
			block := is_word(t, "{")
			proc_body := s.body[i]
			inside := len(s.bindings)
			inherited := visible
			if proc_body.isolated {
				inherited = inside
				parameter_names(s, proc_body.parameters, i+1) or_return
				parameter_names(s, proc_body.results, i+1) or_return
			}
			if i == loop_open {scope_names(s, loop_first, loop_last, i+1) or_return}
			nested_fields := block && i > 0 && is_word(s.list[i-1], "struct")
			if nested_fields {inherited = inside}
			scoped := block && (statements || proc_body.isolated) && !nested_fields
			scope_walk(s, i+1, end_group, inherited, scoped, nested_fields,
			           proc_body.isolated || (bind_here && !conditional), nesting+1) or_return
			resize(&s.bindings, inside)
			i = end_group
			if scoped {statement_start = i+1}
		}
		if is_word(t, ";") {statement_start = i+1}
	}
	return nil
}

@(private)
local_occurrences :: proc(list: []Token, text: string, allocator: mem.Allocator) -> (out: []bool, err: mem.Allocator_Error) {
	local := make([]bool, len(list), allocator) or_return
	published := false
	defer if !published {delete(local, allocator)}
	peer := make([]int, len(list), allocator) or_return
	defer delete(peer, allocator)
	body := make([]Procedure_Body, len(list), allocator) or_return
	defer delete(body, allocator)
	opens := make([dynamic]int, allocator) or_return
	defer delete(opens)
	for t, i in list {
		peer[i] = -1
		switch program_depth(t) {
		case 1:
			append(&opens, i) or_return
		case -1:
			if len(opens) == 0 {published = true; return local, nil}
			open := pop(&opens)
			pair := [2]u8{list[open].text[0], t.text[0]}
			if !has({"()", "[]", "{}"}, string(pair[:])) {
				published = true
				return local, nil
			}
			peer[open], peer[i] = i, open
		}
	}
	if len(opens) != 0 {published = true; return local, nil}
	s := Program_Scopes{text = text, list = list, peer = peer, body = body, local = local}
	s.bindings = make([dynamic]Scope_Binding, allocator) or_return
	defer delete(s.bindings)
	for t, i in list {
		if !is_word(t, "proc") {continue}
		open, item := procedure_body(s, i)
		if open >= 0 && !body[open].isolated {body[open] = item}
	}
	scope_walk(&s, 0, len(list), 0, false, false, false, 0) or_return
	published = true
	return local, nil
}
