package main

// TOML 1.0 as Python 3.13's tomllib reads it (tomllib/_parser.py and _re.py), with its
// messages. The whole document is validated; only build.build-dir is returned.

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

Toml_Build :: enum {
	Absent, // the zero value never names a directory
	Not_A_Table,
	Present,
}

TOML_MAX_KEY_PARTS :: 1000
TOML_MAX_DEPTH :: 400

Toml_Kind :: enum {
	Table,
	Array,
	String,
	Other,
}

Toml_Value :: struct {
	kind:  Toml_Kind,
	text:  string,
	table: map[string]^Toml_Value,
	items: [dynamic]^Toml_Value,
}

Toml_Flag :: enum {
	Frozen, // an inline array or table is immutable
	Explicit_Nest, // created explicitly, cannot be opened with [table] again
}

Toml_Flag_Node :: struct {
	flags, recursive: bit_set[Toml_Flag],
	nested:           map[string]^Toml_Flag_Node,
}

Toml_Flags :: struct {
	root:    map[string]^Toml_Flag_Node,
	pending: [dynamic][]string,
}

Toml_Parser :: struct {
	src:   []rune,
	depth: int,
	err:   Text_Error,
}

toml_fail :: proc(p: ^Toml_Parser, pos: int, parts: ..string) -> bool {
	if p.err.kind != "" {return false}
	coord := "end of document"
	if pos < len(p.src) {
		line, last := 1, -1
		for i in 0 ..< pos {
			if p.src[i] == '\n' {
				line += 1
				last = i
			}
		}
		coord = fmt.aprintf("line %d, column %d", line, pos + 1 if line == 1 else pos - last)
	}
	p.err = Text_Error{kind = "TOMLDecodeError", message = strings.concatenate({strings.concatenate(parts), " (at ", coord, ")"})}
	return false
}

toml_text :: proc(src: []rune) -> string {
	b := strings.builder_make()
	for r in src {strings.write_rune(&b, r)}
	return strings.to_string(b)
}

// repr of a key tuple
toml_key_repr :: proc(key: []string) -> string {
	parts := make([]string, len(key))
	for k, i in key {parts[i] = py_repr(k)}
	if len(key) == 1 {return strings.concatenate({"(", parts[0], ",)"})}
	return strings.concatenate({"(", strings.join(parts, ", "), ")"})
}

toml_rune_repr :: proc(r: rune) -> string {
	bytes, n := utf8.encode_rune(r)
	return py_repr(strings.clone(string(bytes[:n])))
}

toml_at :: proc(p: ^Toml_Parser, pos: int) -> rune {
	return p.src[pos] if pos >= 0 && pos < len(p.src) else -1
}

toml_starts :: proc(p: ^Toml_Parser, pos: int, text: string) -> bool {
	i := pos
	for r in text {
		if toml_at(p, i) != r {return false}
		i += 1
	}
	return true
}

is_toml_ws :: proc(r: rune) -> bool {return r == ' ' || r == '\t'}
is_toml_ws_newline :: proc(r: rune) -> bool {return r == ' ' || r == '\t' || r == '\n'}
is_bare_key_rune :: proc(r: rune) -> bool {
	return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_'
}
is_ascii_control :: proc(r: rune) -> bool {return (r >= 0 && r < 32) || r == 127}

toml_skip :: proc(p: ^Toml_Parser, pos: int, predicate: proc(r: rune) -> bool) -> int {
	i := pos
	for i < len(p.src) && predicate(p.src[i]) {i += 1}
	return i
}

// Illegal in a comment and a one line string: control characters except tab.
illegal_in_line :: proc(r: rune) -> bool {return is_ascii_control(r) && r != '\t'}
illegal_in_multiline :: proc(r: rune) -> bool {return is_ascii_control(r) && r != '\t' && r != '\n'}

toml_skip_until :: proc(
	p: ^Toml_Parser,
	pos: int,
	expect: string,
	illegal: proc(r: rune) -> bool,
	fail_on_eof: bool,
) -> (
	end: int,
	ok: bool,
) {
	end = pos
	for end < len(p.src) && !toml_starts(p, end, expect) {end += 1}
	if end >= len(p.src) && fail_on_eof {
		return 0, toml_fail(p, len(p.src), "Expected ", py_repr(expect))
	}
	for i in pos ..< end {
		if illegal(p.src[i]) {
			return 0, toml_fail(p, i, "Found invalid character ", toml_rune_repr(p.src[i]))
		}
	}
	return end, true
}

toml_skip_comment :: proc(p: ^Toml_Parser, pos: int) -> (end: int, ok: bool) {
	if toml_at(p, pos) != '#' {return pos, true}
	return toml_skip_until(p, pos + 1, "\n", illegal_in_line, false)
}

toml_skip_array_space :: proc(p: ^Toml_Parser, pos: int) -> (end: int, ok: bool) {
	end = pos
	for {
		before := end
		end = toml_skip(p, end, is_toml_ws_newline)
		end = toml_skip_comment(p, end) or_return
		if end == before {return end, true}
	}
}

toml_flag_child :: proc(table: ^map[string]^Toml_Flag_Node, key: string) -> ^Toml_Flag_Node {
	if node, found := table[key]; found {return node}
	node := new(Toml_Flag_Node)
	table[key] = node
	return node
}

toml_flag_set :: proc(f: ^Toml_Flags, key: []string, flag: Toml_Flag, recursive: bool) {
	table := &f.root
	for k in key[:len(key) - 1] {table = &toml_flag_child(table, k).nested}
	node := toml_flag_child(table, key[len(key) - 1])
	if recursive {node.recursive += {flag}} else {node.flags += {flag}}
}

toml_flag_is :: proc(f: ^Toml_Flags, key: []string, flag: Toml_Flag) -> bool {
	if len(key) == 0 {return false} // the document root has no flags
	table := &f.root
	for k in key[:len(key) - 1] {
		node, found := table[k]
		if !found {return false}
		if flag in node.recursive {return true}
		table = &node.nested
	}
	node, found := table[key[len(key) - 1]]
	return found && (flag in node.flags || flag in node.recursive)
}

toml_flag_unset_all :: proc(f: ^Toml_Flags, key: []string) {
	table := &f.root
	for k in key[:len(key) - 1] {
		node, found := table[k]
		if !found {return}
		table = &node.nested
	}
	delete_key(table, key[len(key) - 1])
}

toml_finalize :: proc(f: ^Toml_Flags) {
	for key in f.pending {toml_flag_set(f, key, .Explicit_Nest, false)}
	clear(&f.pending)
}

toml_new :: proc(kind: Toml_Kind, text := "") -> ^Toml_Value {
	v := new(Toml_Value)
	v.kind, v.text = kind, text
	return v
}

// ok is false where tomllib raises KeyError.
toml_nest :: proc(root: ^Toml_Value, key: []string, access_lists: bool) -> (^Toml_Value, bool) {
	cont := root
	for k in key {
		next, found := cont.table[k]
		if !found {
			next = toml_new(.Table)
			cont.table[k] = next
		}
		cont = next
		if access_lists && cont.kind == .Array {
			if len(cont.items) == 0 {return nil, false}
			cont = cont.items[len(cont.items) - 1]
		}
		if cont.kind != .Table {return nil, false}
	}
	return cont, true
}

toml_key_part :: proc(p: ^Toml_Parser, pos: int) -> (end: int, part: string, ok: bool) {
	c := toml_at(p, pos)
	if c >= 0 && is_bare_key_rune(c) {
		end = toml_skip(p, pos, is_bare_key_rune)
		return end, toml_text(p.src[pos:end]), true
	}
	if c == '\'' {return toml_literal(p, pos)}
	if c == '"' {return toml_basic(p, pos + 1, false)}
	return 0, "", toml_fail(p, pos, "Invalid initial character for a key part")
}

toml_key :: proc(p: ^Toml_Parser, pos: int) -> (end: int, key: []string, ok: bool) {
	parts := make([dynamic]string)
	at, part := toml_key_part(p, pos) or_return
	append(&parts, part)
	at = toml_skip(p, at, is_toml_ws)
	for toml_at(p, at) == '.' {
		at = toml_skip(p, at + 1, is_toml_ws)
		at, part = toml_key_part(p, at) or_return
		append(&parts, part)
		if len(parts) > TOML_MAX_KEY_PARTS {
			if p.err.kind == "" {
				p.err = Text_Error{kind = "RecursionError", message = "TOML key has more than the allowed 1000 parts"}
			}
			return 0, nil, false
		}
		at = toml_skip(p, at, is_toml_ws)
	}
	return at, parts[:], true
}

toml_literal :: proc(p: ^Toml_Parser, pos: int) -> (end: int, text: string, ok: bool) {
	start := pos + 1
	close := toml_skip_until(p, start, "'", illegal_in_line, true) or_return
	return close + 1, toml_text(p.src[start:close]), true
}

toml_hex :: proc(p: ^Toml_Parser, pos, length: int) -> (end: int, value: rune, ok: bool) {
	code := 0
	valid := pos + length <= len(p.src)
	for i := pos; valid && i < pos + length; i += 1 {
		r := p.src[i]
		h := hex_value(u8(r)) if r < 128 else -1
		if h < 0 {valid = false} else {code = code * 16 + h}
	}
	if !valid {return 0, 0, toml_fail(p, pos, "Invalid hex value")}
	end = pos + length
	if !((code >= 0 && code <= 0xD7FF) || (code >= 0xE000 && code <= 0x10FFFF)) {
		return 0, 0, toml_fail(p, end, "Escaped character is not a Unicode scalar value")
	}
	return end, rune(code), true
}

toml_escape :: proc(p: ^Toml_Parser, pos: int, multiline: bool, out: ^strings.Builder) -> (end: int, ok: bool) {
	second := toml_at(p, pos + 1)
	end = pos + 2
	if multiline && (second == ' ' || second == '\t' || second == '\n') {
		if second != '\n' {
			end = toml_skip(p, end, is_toml_ws)
			if end >= len(p.src) {return end, true}
			if p.src[end] != '\n' {return 0, toml_fail(p, end, "Unescaped '\\' in a string")}
			end += 1
		}
		return toml_skip(p, end, is_toml_ws_newline), true
	}
	if second == 'u' || second == 'U' {
		next, value := toml_hex(p, end, 4 if second == 'u' else 8) or_return
		strings.write_rune(out, value)
		return next, true
	}
	switch second {
	case 'b':
		strings.write_byte(out, '\b')
	case 't':
		strings.write_byte(out, '\t')
	case 'n':
		strings.write_byte(out, '\n')
	case 'f':
		strings.write_byte(out, '\f')
	case 'r':
		strings.write_byte(out, '\r')
	case '"':
		strings.write_byte(out, '"')
	case '\\':
		strings.write_byte(out, '\\')
	case:
		return 0, toml_fail(p, end, "Unescaped '\\' in a string")
	}
	return end, true
}

// pos is after the opening quotes.
toml_basic :: proc(p: ^Toml_Parser, pos: int, multiline: bool) -> (end: int, text: string, ok: bool) {
	out := strings.builder_make()
	at := pos
	for {
		if at >= len(p.src) {return 0, "", toml_fail(p, at, "Unterminated string")}
		c := p.src[at]
		if c == '"' {
			if !multiline {return at + 1, strings.to_string(out), true}
			if toml_starts(p, at, "\"\"\"") {return at + 3, strings.to_string(out), true}
			strings.write_rune(&out, c)
			at += 1
			continue
		}
		if c == '\\' {
			at = toml_escape(p, at, multiline, &out) or_return
			continue
		}
		if illegal_in_multiline(c) if multiline else illegal_in_line(c) {
			return 0, "", toml_fail(p, at, "Illegal character ", toml_rune_repr(c))
		}
		strings.write_rune(&out, c)
		at += 1
	}
}

toml_multiline :: proc(p: ^Toml_Parser, pos: int, literal: bool) -> (end: int, text: string, ok: bool) {
	at := pos + 3
	if toml_at(p, at) == '\n' {at += 1}
	delim: rune = '\'' if literal else '"'
	if literal {
		close := toml_skip_until(p, at, "'''", illegal_in_multiline, true) or_return
		text = toml_text(p.src[at:close])
		end = close + 3
	} else {
		end, text = toml_basic(p, at, true) or_return
	}
	// At most two more quotes belong to the string.
	extra := 0
	for extra < 2 && toml_at(p, end) == delim {
		end += 1
		extra += 1
	}
	if extra > 0 {
		text = strings.concatenate({text, strings.repeat("'" if literal else "\"", extra)})
	}
	return end, text, true
}

toml_is_digit :: proc(p: ^Toml_Parser, pos: int) -> bool {
	r := toml_at(p, pos)
	return r >= '0' && r <= '9'
}

// D(_?D)* for the digit class of base, starting at pos; pos when there is no digit.
toml_digits :: proc(p: ^Toml_Parser, pos, base: int) -> int {
	digit :: proc(p: ^Toml_Parser, pos, base: int) -> bool {
		r := toml_at(p, pos)
		if r < 0 || r > 127 {return false}
		h := hex_value(u8(r))
		return h >= 0 && h < base
	}
	if !digit(p, pos, base) {return pos}
	at := pos + 1
	for {
		if digit(p, at, base) {
			at += 1
		} else if toml_at(p, at) == '_' && digit(p, at + 1, base) {
			at += 2
		} else {
			return at
		}
	}
}

// RE_NUMBER
toml_number :: proc(p: ^Toml_Parser, pos: int) -> (end: int, found, ok: bool) {
	if toml_at(p, pos) == '0' {
		base := 0
		switch toml_at(p, pos + 1) {
		case 'x':
			base = 16
		case 'b':
			base = 2
		case 'o':
			base = 8
		}
		if base != 0 {
			at := toml_digits(p, pos + 2, base)
			if at > pos + 2 {return at, true, true}
		}
	}
	at := pos
	if toml_at(p, at) == '+' || toml_at(p, at) == '-' {at += 1}
	if !toml_is_digit(p, at) {return pos, false, true}
	start := at
	if toml_at(p, at) == '0' {
		at += 1
	} else {
		at = toml_digits(p, at, 10)
	}
	integer_end := at
	is_float := false
	if toml_at(p, at) == '.' && toml_is_digit(p, at + 1) {
		at = toml_digits(p, at + 1, 10)
		is_float = true
	}
	if toml_at(p, at) == 'e' || toml_at(p, at) == 'E' {
		j := at + 1
		if toml_at(p, j) == '+' || toml_at(p, j) == '-' {j += 1}
		if toml_is_digit(p, j) {
			at = toml_digits(p, j, 10)
			is_float = true
		}
	}
	if !is_float {
		count := 0
		for i in start ..< integer_end {
			if p.src[i] != '_' {count += 1}
		}
		if count > INT_MAX_STR_DIGITS {
			if p.err.kind == "" {
				p.err = Text_Error{kind = "ValueError", message = fmt.aprintf("Exceeds the limit (%d digits) for integer string conversion: value has %d digits; use sys.set_int_max_str_digits() to increase the limit", INT_MAX_STR_DIGITS, count)}
			}
			return pos, false, false
		}
	}
	return at, true, true
}

toml_two :: proc(p: ^Toml_Parser, pos: int) -> int {
	if !toml_is_digit(p, pos) || !toml_is_digit(p, pos + 1) {return -1}
	return int(p.src[pos] - '0') * 10 + int(p.src[pos + 1] - '0')
}

// hh:mm:ss with up to any number of fraction digits; pos when there is no time.
toml_time :: proc(p: ^Toml_Parser, pos: int) -> int {
	h, m, s := toml_two(p, pos), toml_two(p, pos + 3), toml_two(p, pos + 6)
	if h < 0 || h > 23 || toml_at(p, pos + 2) != ':' || m < 0 || m > 59 || toml_at(p, pos + 5) != ':' || s < 0 || s > 59 {
		return pos
	}
	at := pos + 8
	if toml_at(p, at) == '.' && toml_is_digit(p, at + 1) {
		at += 1
		for toml_is_digit(p, at) {at += 1}
	}
	return at
}

// RE_DATETIME. valid is false for a date the calendar does not have.
toml_datetime :: proc(p: ^Toml_Parser, pos: int) -> (end: int, found, valid: bool) {
	year_high, year_low := toml_two(p, pos), toml_two(p, pos + 2)
	month, day := toml_two(p, pos + 5), toml_two(p, pos + 8)
	if year_high < 0 || year_low < 0 || toml_at(p, pos + 4) != '-' || month < 1 || month > 12 || toml_at(p, pos + 7) != '-' || day < 1 || day > 31 {
		return pos, false, false
	}
	year := year_high * 100 + year_low
	days := [?]int{31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
	limit := days[month - 1]
	if month == 2 && year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) {limit = 29}
	end = pos + 10
	separator := toml_at(p, end)
	if separator == 'T' || separator == 't' || separator == ' ' {
		after := toml_time(p, end + 1)
		if after > end + 1 {
			end = after
			c := toml_at(p, end)
			if c == 'Z' || c == 'z' {
				end += 1
			} else if c == '+' || c == '-' {
				h, m := toml_two(p, end + 1), toml_two(p, end + 4)
				if h >= 0 && h <= 23 && toml_at(p, end + 3) == ':' && m >= 0 && m <= 59 {end += 6}
			}
		}
	}
	return end, true, year >= 1 && day <= limit
}

toml_value :: proc(p: ^Toml_Parser, pos: int) -> (end: int, value: ^Toml_Value, ok: bool) {
	other := toml_new(.Other)
	c := toml_at(p, pos)
	switch c {
	case '"':
		if toml_starts(p, pos, "\"\"\"") {
			at, text := toml_multiline(p, pos, false) or_return
			return at, toml_new(.String, text), true
		}
		at, text := toml_basic(p, pos + 1, false) or_return
		return at, toml_new(.String, text), true
	case '\'':
		if toml_starts(p, pos, "'''") {
			at, text := toml_multiline(p, pos, true) or_return
			return at, toml_new(.String, text), true
		}
		at, text := toml_literal(p, pos) or_return
		return at, toml_new(.String, text), true
	case 't':
		if toml_starts(p, pos, "true") {return pos + 4, other, true}
	case 'f':
		if toml_starts(p, pos, "false") {return pos + 5, other, true}
	case '[', '{':
		p.depth += 1
		defer p.depth -= 1
		if p.depth > TOML_MAX_DEPTH {
			if p.err.kind == "" {
				p.err = Text_Error{kind = "RecursionError", message = "maximum recursion depth exceeded"}
			}
			return 0, nil, false
		}
		if c == '[' {return toml_array(p, pos)}
		return toml_inline_table(p, pos)
	}
	if after, found, valid := toml_datetime(p, pos); found {
		if !valid {return 0, nil, toml_fail(p, pos, "Invalid date or datetime")}
		return after, other, true
	}
	if after := toml_time(p, pos); after > pos {return after, other, true}
	after, found := toml_number(p, pos) or_return
	if found {
		other.text = toml_text(p.src[pos:after])
		return after, other, true
	}
	if toml_starts(p, pos, "inf") || toml_starts(p, pos, "nan") {return pos + 3, other, true}
	for special in ([]string{"-inf", "+inf", "-nan", "+nan"}) {
		if toml_starts(p, pos, special) {return pos + 4, other, true}
	}
	return 0, nil, toml_fail(p, pos, "Invalid value")
}

toml_array :: proc(p: ^Toml_Parser, pos: int) -> (end: int, value: ^Toml_Value, ok: bool) {
	array := toml_new(.Array)
	at := toml_skip_array_space(p, pos + 1) or_return
	if toml_at(p, at) == ']' {return at + 1, array, true}
	for {
		next, item := toml_value(p, at) or_return
		append(&array.items, item)
		at = toml_skip_array_space(p, next) or_return
		if toml_at(p, at) == ']' {return at + 1, array, true}
		if toml_at(p, at) != ',' {return 0, nil, toml_fail(p, at, "Unclosed array")}
		at = toml_skip_array_space(p, at + 1) or_return
		if toml_at(p, at) == ']' {return at + 1, array, true}
	}
}

toml_pair :: proc(p: ^Toml_Parser, pos: int) -> (end: int, key: []string, value: ^Toml_Value, ok: bool) {
	at: int
	at, key = toml_key(p, pos) or_return
	if toml_at(p, at) != '=' {
		return 0, nil, nil, toml_fail(p, at, "Expected '=' after a key in a key/value pair")
	}
	at = toml_skip(p, at + 1, is_toml_ws)
	end, value = toml_value(p, at) or_return
	return end, key, value, true
}

toml_inline_table :: proc(p: ^Toml_Parser, pos: int) -> (end: int, value: ^Toml_Value, ok: bool) {
	table := toml_new(.Table)
	flags: Toml_Flags
	at := toml_skip(p, pos + 1, is_toml_ws)
	if toml_at(p, at) == '}' {return at + 1, table, true}
	for {
		next, key, item := toml_pair(p, at) or_return
		at = next
		stem := key[len(key) - 1]
		if toml_flag_is(&flags, key, .Frozen) {
			return 0, nil, toml_fail(p, at, "Cannot mutate immutable namespace ", toml_key_repr(key))
		}
		nest, nested := toml_nest(table, key[:len(key) - 1], false)
		if !nested {return 0, nil, toml_fail(p, at, "Cannot overwrite a value")}
		if stem in nest.table {
			return 0, nil, toml_fail(p, at, "Duplicate inline table key ", py_repr(stem))
		}
		nest.table[stem] = item
		at = toml_skip(p, at, is_toml_ws)
		if toml_at(p, at) == '}' {return at + 1, table, true}
		if toml_at(p, at) != ',' {return 0, nil, toml_fail(p, at, "Unclosed inline table")}
		if item.kind == .Table || item.kind == .Array {toml_flag_set(&flags, key, .Frozen, true)}
		at = toml_skip(p, at + 1, is_toml_ws)
	}
}

Toml_Document :: struct {
	root:   ^Toml_Value,
	flags:  Toml_Flags,
	header: []string,
}

toml_concat :: proc(a, b: []string) -> []string {
	out := make([]string, len(a) + len(b))
	copy(out, a)
	copy(out[len(a):], b)
	return out
}

toml_key_value_rule :: proc(p: ^Toml_Parser, doc: ^Toml_Document, pos: int) -> (end: int, ok: bool) {
	at, key, value := toml_pair(p, pos) or_return
	stem := key[len(key) - 1]
	parent := toml_concat(doc.header, key[:len(key) - 1])
	for i in 1 ..< len(key) {
		cont := parent[:len(doc.header) + i]
		// Dotted keys must not redefine an existing table.
		if toml_flag_is(&doc.flags, cont, .Explicit_Nest) {
			return 0, toml_fail(p, at, "Cannot redefine namespace ", toml_key_repr(cont))
		}
		append(&doc.flags.pending, cont)
	}
	if toml_flag_is(&doc.flags, parent, .Frozen) {
		return 0, toml_fail(p, at, "Cannot mutate immutable namespace ", toml_key_repr(parent))
	}
	nest, nested := toml_nest(doc.root, parent, true)
	if !nested || stem in nest.table {return 0, toml_fail(p, at, "Cannot overwrite a value")}
	if value.kind == .Table || value.kind == .Array {
		toml_flag_set(&doc.flags, toml_concat(doc.header, key), .Frozen, true)
	}
	nest.table[stem] = value
	return at, true
}

toml_table_rule :: proc(p: ^Toml_Parser, doc: ^Toml_Document, pos: int) -> (end: int, ok: bool) {
	at := toml_skip(p, pos + 1, is_toml_ws)
	next, key := toml_key(p, at) or_return
	if toml_flag_is(&doc.flags, key, .Explicit_Nest) || toml_flag_is(&doc.flags, key, .Frozen) {
		return 0, toml_fail(p, next, "Cannot declare ", toml_key_repr(key), " twice")
	}
	toml_flag_set(&doc.flags, key, .Explicit_Nest, false)
	if _, nested := toml_nest(doc.root, key, true); !nested {
		return 0, toml_fail(p, next, "Cannot overwrite a value")
	}
	if toml_at(p, next) != ']' {return 0, toml_fail(p, next, "Expected ']' at the end of a table declaration")}
	doc.header = key
	return next + 1, true
}

toml_array_rule :: proc(p: ^Toml_Parser, doc: ^Toml_Document, pos: int) -> (end: int, ok: bool) {
	at := toml_skip(p, pos + 2, is_toml_ws)
	next, key := toml_key(p, at) or_return
	if toml_flag_is(&doc.flags, key, .Frozen) {
		return 0, toml_fail(p, next, "Cannot mutate immutable namespace ", toml_key_repr(key))
	}
	// The namespace now points to another empty list item, but this key itself stays
	// unavailable to a table declaration.
	toml_flag_unset_all(&doc.flags, key)
	toml_flag_set(&doc.flags, key, .Explicit_Nest, false)
	cont, nested := toml_nest(doc.root, key[:len(key) - 1], true)
	if !nested {return 0, toml_fail(p, next, "Cannot overwrite a value")}
	last := key[len(key) - 1]
	list, found := cont.table[last]
	if found {
		if list.kind != .Array {return 0, toml_fail(p, next, "Cannot overwrite a value")}
	} else {
		list = toml_new(.Array)
		cont.table[last] = list
	}
	append(&list.items, toml_new(.Table))
	if !toml_starts(p, next, "]]") {return 0, toml_fail(p, next, "Expected ']]' at the end of an array declaration")}
	doc.header = key
	return next + 2, true
}

toml_document :: proc(p: ^Toml_Parser, doc: ^Toml_Document) -> bool {
	pos := 0
	for {
		pos = toml_skip(p, pos, is_toml_ws)
		if pos >= len(p.src) {return true}
		c := p.src[pos]
		if c == '\n' {
			pos += 1
			continue
		}
		if is_bare_key_rune(c) || c == '"' || c == '\'' {
			pos = toml_key_value_rule(p, doc, pos) or_return
			pos = toml_skip(p, pos, is_toml_ws)
		} else if c == '[' {
			toml_finalize(&doc.flags)
			if toml_at(p, pos + 1) == '[' {
				pos = toml_array_rule(p, doc, pos) or_return
			} else {
				pos = toml_table_rule(p, doc, pos) or_return
			}
			pos = toml_skip(p, pos, is_toml_ws)
		} else if c != '#' {
			return toml_fail(p, pos, "Invalid statement")
		}
		pos = toml_skip_comment(p, pos) or_return
		if pos >= len(p.src) {return true}
		if p.src[pos] != '\n' {
			return toml_fail(p, pos, "Expected newline or end of document after a statement")
		}
		pos += 1
	}
}

toml_setting :: proc(text, table, key: string) -> (value: ^Toml_Value, state: Toml_Build, err: Text_Error) {
	src := make([dynamic]rune, 0, len(text))
	for r in text {append(&src, r)}
	// tomllib reads CRLF as LF.
	n := 0
	for i := 0; i < len(src); i += 1 {
		if src[i] == '\r' && i + 1 < len(src) && src[i + 1] == '\n' {continue}
		src[n] = src[i]
		n += 1
	}
	p := Toml_Parser{src = src[:n]}
	doc := Toml_Document{root = toml_new(.Table)}
	if !toml_document(&p, &doc) {return nil, .Absent, p.err}
	build, found := doc.root.table[table]
	if !found {return nil, .Absent, {}}
	if build.kind != .Table {return nil, .Not_A_Table, {}}
	item, present := build.table[key]
	if !present {return nil, .Absent, {}}
	return item, .Present, {}
}

// Retain the build policy's string-or-null contract.
toml_build_dir :: proc(text: string) -> (Json_Data, Toml_Build, Text_Error) {
	item, state, err := toml_setting(text, "build", "build-dir")
	if state != .Present || err.kind != "" {return nil, state, err}
	if item.kind == .String {return item.text, state, err}
	return Json_Kind_Null{}, state, err
}
