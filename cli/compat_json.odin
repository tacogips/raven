package main

// Python's json module: loads (with its error messages) and dumps.

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

Json_Number_Int :: distinct string // canonical digits, at most 4300 (as Python)
Json_Kind_Null :: struct {}
Json_Pair :: struct {
	key:   string,
	value: Json_Data,
}
Json_Dict :: distinct []Json_Pair // first position, last value of a repeated key
Json_List :: distinct []Json_Data
Json_Data :: union {
	Json_Kind_Null,
	bool,
	Json_Number_Int,
	f64,
	string,
	Json_List,
	Json_Dict,
}

JSON_MAX_DEPTH :: 2000
INT_MAX_STR_DIGITS :: 4300

Json_Parser :: struct {
	text:  string,
	at:    int, // byte offset
	depth: int,
	err:   Text_Error,
}

// Python counts offsets in code points; a stored surrogate is one.
code_points :: proc(text: string) -> int {
	n := 0
	for i := 0; i < len(text); n += 1 {
		_, size := next_code(text, i)
		i += size
	}
	return n
}

json_fail_at :: proc(p: ^Json_Parser, message: string, offset: int) {
	if p.err.kind != "" {return}
	before := p.text[:offset]
	line := strings.count(before, "\n") + 1
	nl := strings.last_index_byte(before, '\n')
	column := code_points(before[nl + 1:]) + 1
	p.err = Text_Error {
		kind    = "json.decoder.JSONDecodeError",
		message = fmt.aprintf("%s: line %d column %d (char %d)", message, line, column, code_points(before)),
	}
}

json_space :: proc(p: ^Json_Parser) {
	for p.at < len(p.text) {
		switch p.text[p.at] {
		case ' ', '\t', '\n', '\r':
			p.at += 1
		case:
			return
		}
	}
}

json_peek :: proc(p: ^Json_Parser) -> u8 {
	return p.text[p.at] if p.at < len(p.text) else 0
}

hex_value :: proc(c: u8) -> int {
	switch c {
	case '0' ..= '9':
		return int(c - '0')
	case 'a' ..= 'f':
		return int(c - 'a') + 10
	case 'A' ..= 'F':
		return int(c - 'A') + 10
	}
	return -1
}

json_hex4 :: proc(p: ^Json_Parser, at: int) -> (value: int, ok: bool) {
	for i in at ..< at + 4 {
		h := hex_value(p.text[i])
		if h < 0 {return 0, false}
		value = value * 16 + h
	}
	return value, true
}

// A lone surrogate is stored in its three byte form.
write_code :: proc(b: ^strings.Builder, c: int) {
	if c >= 0xD800 && c <= 0xDFFF {
		strings.write_byte(b, u8(0xE0 | c >> 12))
		strings.write_byte(b, u8(0x80 | (c >> 6 & 0x3F)))
		strings.write_byte(b, u8(0x80 | (c & 0x3F)))
		return
	}
	bytes, n := utf8.encode_rune(rune(c))
	strings.write_bytes(b, bytes[:n])
}

// p.at is at the opening quote. Unescaped strings borrow directly from p.text.
json_string :: proc(p: ^Json_Parser) -> (result: string, ok: bool) {
	begin := p.at
	p.at += 1
	b: strings.Builder
	using_builder := false
	chunk := p.at
	n := len(p.text)
	for {
		for p.at < n && p.text[p.at] != '"' && p.text[p.at] != '\\' && p.text[p.at] > 0x1F {
			p.at += 1
		}
		if p.at >= n {
			json_fail_at(p, "Unterminated string starting at", begin)
			return "", false
		}
		c := p.text[p.at]
		if c == '"' {
			if !using_builder {
				out := p.text[chunk:p.at]
				p.at += 1
				return out, true
			}
			strings.write_string(&b, p.text[chunk:p.at])
			p.at += 1
			return strings.to_string(b), true
		}
		if c != '\\' {
			json_fail_at(p, "Invalid control character at", p.at)
			return "", false
		}
		if !using_builder {
			b = strings.builder_make()
			using_builder = true
		}
		strings.write_string(&b, p.text[chunk:p.at])
		slash := p.at
		p.at += 1
		if p.at >= n {
			json_fail_at(p, "Unterminated string starting at", begin)
			return "", false
		}
		esc := p.text[p.at]
		if esc != 'u' {
			switch esc {
			case '"', '\\', '/':
				strings.write_byte(&b, esc)
			case 'b':
				strings.write_byte(&b, '\b')
			case 'f':
				strings.write_byte(&b, '\f')
			case 'n':
				strings.write_byte(&b, '\n')
			case 'r':
				strings.write_byte(&b, '\r')
			case 't':
				strings.write_byte(&b, '\t')
			case:
				json_fail_at(p, "Invalid \\escape", slash)
				return "", false
			}
			p.at += 1
			chunk = p.at
			continue
		}
		u_at := p.at
		p.at += 1
		end := p.at + 4
		// CPython requires at least one character after the four digits.
		if end >= n || code_points_at_least(p.text[p.at:], 5) == false {
			json_fail_at(p, "Invalid \\uXXXX escape", u_at)
			return "", false
		}
		value, hex_ok := json_hex4(p, p.at)
		if !hex_ok {
			json_fail_at(p, "Invalid \\uXXXX escape", u_at)
			return "", false
		}
		p.at = end
		if value >= 0xD800 && value <= 0xDBFF && p.at + 6 < n && p.text[p.at] == '\\' && p.text[p.at + 1] == 'u' {
			low, low_ok := json_hex4(p, p.at + 2)
			if !low_ok {
				json_fail_at(p, "Invalid \\uXXXX escape", p.at + 1)
				return "", false
			}
			if low >= 0xDC00 && low <= 0xDFFF {
				value = 0x10000 + ((value - 0xD800) << 10 | (low - 0xDC00))
				p.at += 6
			}
		}
		write_code(&b, value)
		chunk = p.at
	}
}

// True when text holds at least n code points; reads no more than needed.
code_points_at_least :: proc(text: string, n: int) -> bool {
	i := 0
	for _ in 0 ..< n {
		if i >= len(text) {return false}
		_, size := next_code(text, i)
		i += size
	}
	return true
}

is_digit_at :: proc(text: string, i: int) -> bool {
	return i < len(text) && text[i] >= '0' && text[i] <= '9'
}

json_number :: proc(p: ^Json_Parser) -> (value: Json_Data, ok: bool) {
	start := p.at
	i := p.at
	t := p.text
	if i < len(t) && t[i] == '-' {i += 1}
	if !is_digit_at(t, i) {return nil, false}
	if t[i] == '0' {
		i += 1
	} else {
		for is_digit_at(t, i) {i += 1}
	}
	int_end := i
	is_float := false
	if i < len(t) && t[i] == '.' && is_digit_at(t, i + 1) {
		is_float = true
		i += 2
		for is_digit_at(t, i) {i += 1}
	}
	if i < len(t) && (t[i] == 'e' || t[i] == 'E') {
		j := i + 1
		if j < len(t) && (t[j] == '+' || t[j] == '-') {j += 1}
		if is_digit_at(t, j) {
			is_float = true
			i = j
			for is_digit_at(t, i) {i += 1}
		}
	}
	p.at = i
	if is_float {
		// ok is false together with an infinity for an overflow, which Python accepts.
		f, _ := strconv.parse_f64(t[start:i])
		return f, true
	}
	digits := t[start:int_end]
	count := len(digits) - (1 if digits[0] == '-' else 0)
	if count > INT_MAX_STR_DIGITS {
		p.err = Text_Error {
			kind    = "ValueError",
			message = fmt.aprintf("Exceeds the limit (%d digits) for integer string conversion: value has %d digits; use sys.set_int_max_str_digits() to increase the limit", INT_MAX_STR_DIGITS, count),
		}
		return nil, false
	}
	if digits == "-0" {digits = "0"}
	return Json_Number_Int(digits), true
}

json_value :: proc(p: ^Json_Parser) -> (value: Json_Data, ok: bool) {
	start := p.at
	switch json_peek(p) {
	case '"':
		s, sok := json_string(p)
		return s, sok
	case '{':
		return json_object(p)
	case '[':
		return json_array(p)
	}
	rest := p.text[p.at:]
	switch {
	case strings.has_prefix(rest, "null"):
		p.at += 4
		return Json_Kind_Null{}, true
	case strings.has_prefix(rest, "true"):
		p.at += 4
		return true, true
	case strings.has_prefix(rest, "false"):
		p.at += 5
		return false, true
	case strings.has_prefix(rest, "NaN"):
		p.at += 3
		return nan_value(), true
	case strings.has_prefix(rest, "Infinity"):
		p.at += 8
		return inf_value(1), true
	case strings.has_prefix(rest, "-Infinity"):
		p.at += 9
		return inf_value(-1), true
	}
	if v, nok := json_number(p); nok {return v, true}
	json_fail_at(p, "Expecting value", start)
	return nil, false
}

nan_value :: proc() -> f64 {
	return f64(0h7ff8_0000_0000_0000)
}

inf_value :: proc(sign: int) -> f64 {
	if sign < 0 {return f64(0hfff0_0000_0000_0000)}
	return f64(0h7ff0_0000_0000_0000)
}

json_enter :: proc(p: ^Json_Parser, what: string) -> bool {
	p.depth += 1
	if p.depth <= JSON_MAX_DEPTH {return true}
	if p.err.kind == "" {
		p.err = Text_Error{kind = "RecursionError", message = fmt.aprintf("maximum recursion depth exceeded while decoding a JSON %s from a unicode string", what)}
	}
	return false
}

json_object :: proc(p: ^Json_Parser) -> (value: Json_Data, ok: bool) {
	if !json_enter(p, "object") {return nil, false}
	defer p.depth -= 1
	p.at += 1
	pairs := make([dynamic]Json_Pair)
	seen := make(map[string]int)
	json_space(p)
	if json_peek(p) == '}' {
		p.at += 1
		return Json_Dict(pairs[:]), true
	}
	for {
		if json_peek(p) != '"' {
			json_fail_at(p, "Expecting property name enclosed in double quotes", p.at)
			return nil, false
		}
		key := json_string(p) or_return
		json_space(p)
		if json_peek(p) != ':' {
			json_fail_at(p, "Expecting ':' delimiter", p.at)
			return nil, false
		}
		p.at += 1
		json_space(p)
		item := json_value(p) or_return
		if index, found := seen[key]; found {
			pairs[index].value = item
		} else {
			seen[key] = len(pairs)
			append(&pairs, Json_Pair{key, item})
		}
		json_space(p)
		if json_peek(p) == '}' {break}
		if json_peek(p) != ',' {
			json_fail_at(p, "Expecting ',' delimiter", p.at)
			return nil, false
		}
		comma := p.at
		p.at += 1
		json_space(p)
		if json_peek(p) == '}' {
			json_fail_at(p, "Illegal trailing comma before end of object", comma)
			return nil, false
		}
	}
	p.at += 1
	return Json_Dict(pairs[:]), true
}

json_array :: proc(p: ^Json_Parser) -> (value: Json_Data, ok: bool) {
	if !json_enter(p, "array") {return nil, false}
	defer p.depth -= 1
	p.at += 1
	items := make([dynamic]Json_Data)
	json_space(p)
	if json_peek(p) == ']' {
		p.at += 1
		return Json_List(items[:]), true
	}
	for {
		item := json_value(p) or_return
		append(&items, item)
		json_space(p)
		if json_peek(p) == ']' {break}
		if json_peek(p) != ',' {
			json_fail_at(p, "Expecting ',' delimiter", p.at)
			return nil, false
		}
		comma := p.at
		p.at += 1
		json_space(p)
		if json_peek(p) == ']' {
			json_fail_at(p, "Illegal trailing comma before end of array", comma)
			return nil, false
		}
	}
	p.at += 1
	return Json_List(items[:]), true
}

// Pure. json.loads of a str.
json_loads :: proc(text: string) -> (value: Json_Data, err: Text_Error) {
	p := Json_Parser{text = text}
	if strings.has_prefix(text, "\uFEFF") {
		json_fail_at(&p, "Unexpected UTF-8 BOM (decode using utf-8-sig)", 0)
		return nil, p.err
	}
	json_space(&p)
	v, ok := json_value(&p)
	if !ok {return nil, p.err}
	json_space(&p)
	if p.at < len(p.text) {
		json_fail_at(&p, "Extra data", p.at)
		return nil, p.err
	}
	return v, {}
}

json_write_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case '\b':
			strings.write_string(b, "\\b")
		case '\f':
			strings.write_string(b, "\\f")
		case:
			if c < 0x20 {
				fmt.sbprintf(b, "\\u%04x", int(c))
			} else {
				strings.write_byte(b, c)
			}
		}
	}
	strings.write_byte(b, '"')
}

// Python's jstr(): a string as a JSON literal.
json_quote :: proc(s: string) -> string {
	b := strings.builder_make()
	json_write_string(&b, s)
	return strings.to_string(b)
}

// Python's repr() of a float: the shortest digits, laid out by Python's rules.
float_repr :: proc(value: f64) -> string {
	bits := transmute(u64)value
	negative := bits >> 63 != 0
	if value != value {return "nan"}
	if value == inf_value(1) {return "inf"}
	if value == inf_value(-1) {return "-inf"}
	if value == 0 {return "-0.0" if negative else "0.0"}
	buf: [64]byte
	// "e" form with the shortest precision: [+-]d[.ddd]e[+-]dd
	e, _ := strconv.write_float(buf[:], value, 'e', -1, 64)
	if len(e) > 0 && (e[0] == '+' || e[0] == '-') {e = e[1:]}
	mark := strings.last_index_byte(e, 'e')
	digits := strings.builder_make()
	for c in transmute([]byte)e[:mark] {
		if c != '.' {strings.write_byte(&digits, c)}
	}
	exponent_text := e[mark + 1:]
	sign := 1
	if exponent_text[0] == '-' {sign = -1}
	exponent := 0
	for c in transmute([]byte)exponent_text {
		if c >= '0' && c <= '9' {exponent = exponent * 10 + int(c - '0')}
	}
	exponent *= sign
	d := strings.to_string(digits)
	for len(d) > 1 && d[len(d) - 1] == '0' {d = d[:len(d) - 1]}
	out := strings.builder_make()
	if negative {strings.write_byte(&out, '-')}
	if exponent < -4 || exponent >= 16 {
		strings.write_string(&out, d[:1])
		if len(d) > 1 {
			strings.write_byte(&out, '.')
			strings.write_string(&out, d[1:])
		}
		fmt.sbprintf(&out, "e%c%02d", u8('-') if exponent < 0 else u8('+'), abs(exponent))
	} else if exponent < 0 {
		strings.write_string(&out, "0.")
		for _ in 0 ..< -exponent - 1 {strings.write_byte(&out, '0')}
		strings.write_string(&out, d)
	} else {
		if len(d) > exponent + 1 {
			strings.write_string(&out, d[:exponent + 1])
			strings.write_byte(&out, '.')
			strings.write_string(&out, d[exponent + 1:])
		} else {
			strings.write_string(&out, d)
			for _ in 0 ..< exponent + 1 - len(d) {strings.write_byte(&out, '0')}
			strings.write_string(&out, ".0")
		}
	}
	return strings.to_string(out)
}

json_write_value :: proc(b: ^strings.Builder, value: Json_Data, indent, level: int) {
	newline :: proc(b: ^strings.Builder, indent, level: int) {
		if indent == 0 {return}
		strings.write_byte(b, '\n')
		for _ in 0 ..< indent * level {strings.write_byte(b, ' ')}
	}
	switch v in value {
	case Json_Kind_Null:
		strings.write_string(b, "null")
	case bool:
		strings.write_string(b, "true" if v else "false")
	case Json_Number_Int:
		strings.write_string(b, string(v))
	case f64:
		switch {
		case v != v:
			strings.write_string(b, "NaN")
		case v == inf_value(1):
			strings.write_string(b, "Infinity")
		case v == inf_value(-1):
			strings.write_string(b, "-Infinity")
		case:
			strings.write_string(b, float_repr(v))
		}
	case string:
		json_write_string(b, v)
	case Json_List:
		strings.write_byte(b, '[')
		for item, i in v {
			if i > 0 {strings.write_byte(b, ',')}
			newline(b, indent, level + 1)
			json_write_value(b, item, indent, level + 1)
		}
		if len(v) > 0 {newline(b, indent, level)}
		strings.write_byte(b, ']')
	case Json_Dict:
		strings.write_byte(b, '{')
		for pair, i in v {
			if i > 0 {strings.write_byte(b, ',')}
			newline(b, indent, level + 1)
			json_write_string(b, pair.key)
			strings.write_string(b, ": " if indent > 0 else ":")
			json_write_value(b, pair.value, indent, level + 1)
		}
		if len(v) > 0 {newline(b, indent, level)}
		strings.write_byte(b, '}')
	case:
		strings.write_string(b, "null")
	}
}

// Pure. indent 0 gives separators=(",", ":"); otherwise json.dumps(indent=n).
json_dumps :: proc(value: Json_Data, indent := 0) -> string {
	b := strings.builder_make()
	json_write_value(&b, value, indent, 0)
	return strings.to_string(b)
}

// Pure. Python's truth value.
json_truthy :: proc(value: Json_Data) -> bool {
	switch v in value {
	case Json_Kind_Null:
		return false
	case bool:
		return v
	case Json_Number_Int:
		return v != "0"
	case f64:
		return v != 0
	case string:
		return v != ""
	case Json_List:
		return len(v) > 0
	case Json_Dict:
		return len(v) > 0
	}
	return false
}

// Python's str() of a scalar; false for a container (N2).
json_scalar_text :: proc(value: Json_Data) -> (text: string, ok: bool) {
	switch v in value {
	case Json_Kind_Null:
		return "None", true
	case bool:
		return "True" if v else "False", true
	case Json_Number_Int:
		return string(v), true
	case f64:
		return float_repr(v), true
	case string:
		return v, true
	case Json_List, Json_Dict:
		return "", false
	}
	return "None", true
}

json_get :: proc(dict: Json_Dict, key: string) -> (value: Json_Data, found: bool) {
	for pair in dict {
		if pair.key == key {return pair.value, true}
	}
	return nil, false
}
