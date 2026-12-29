package main

// Minimal failing-prefix shrinker for deterministic sequential ITF traces.
//
// Any runner works that takes trace paths, exits 0 on success, exits 1 on a step
// failure and prints "<path> step <n> action <name> [kind <KIND>]" as the first
// diagnostic line. Prefixes keep every top-level key. Each probe runs twice and must
// produce the same verdict and diagnostic. The shrinker fails closed.
//
// The trace is never re-serialized: a JSON round trip would round large integers,
// repair duplicate keys and turn 5.0 into 5. A scanner only locates byte spans and
// prefixes are spliced from the original text.

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:unicode/utf8"

SHRINK_MAX_DEPTH :: 256
SHRINK_TOKEN_LIMIT :: 4096

Trace_Member :: struct {
	key:                         string,
	start, value_start, value_end: int,
}

// Borrows the decoded trace text.
Trace_Spans :: struct {
	text:    string,
	members: []Trace_Member,
	states:  []string,
}

Scanner :: struct {
	text: string,
	err:  string, // the message without the "Cannot shrink" prefix
}

// JavaScript's \s
is_js_space :: proc(r: rune) -> bool {
	switch r {
	case 0x09 ..= 0x0D, 0x20, 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
		return true
	}
	return false
}

scan_fail :: proc(s: ^Scanner, message: string) -> bool {
	if s.err == "" {s.err = message}
	return false
}

scan_unexpected :: proc(s: ^Scanner, i: int) -> bool {
	return scan_fail(s, fmt.aprintf("unexpected character at offset %d", utf8.rune_count_in_string(s.text[:i])))
}

byte_at :: proc(s: ^Scanner, i: int) -> u8 {
	return s.text[i] if i >= 0 && i < len(s.text) else 0
}

skip_json_space :: proc(s: ^Scanner, i: int) -> int {
	i := i
	for i < len(s.text) {
		switch s.text[i] {
		case ' ', '\t', '\n', '\r':
			i += 1
		case:
			return i
		}
	}
	return i
}

// s.text[i] is the opening quote; the result is after the closing quote.
scan_string :: proc(s: ^Scanner, at: int) -> (end: int, ok: bool) {
	i := at + 1
	for i < len(s.text) {
		if s.text[i] == '\\' {
			i += 1
		} else if s.text[i] == '"' {
			return i + 1, true
		}
		i += 1
	}
	return 0, scan_fail(s, "unterminated string")
}

// 1 to 4096 code points outside , ] } : " { [ and the space set.
scan_token :: proc(s: ^Scanner, i: int) -> (end: int, ok: bool) {
	end = i
	for _ in 0 ..< SHRINK_TOKEN_LIMIT {
		if end >= len(s.text) {break}
		r, n := utf8.decode_rune_in_string(s.text[end:])
		switch r {
		case ',', ']', '}', ':', '"', '{', '[':
			n = 0
		}
		if n == 0 || is_js_space(r) {break}
		end += n
	}
	return end, end > i
}

scan_value :: proc(s: ^Scanner, at, depth: int) -> (end: int, ok: bool) {
	if depth > SHRINK_MAX_DEPTH {return 0, scan_fail(s, "nesting too deep")}
	i := skip_json_space(s, at)
	c := byte_at(s, i)
	if c == '"' {return scan_string(s, i)}
	if c == '{' || c == '[' {
		close: u8 = '}' if c == '{' else ']'
		i = skip_json_space(s, i + 1)
		if byte_at(s, i) == close {return i + 1, true}
		for {
			if c == '{' {
				if byte_at(s, i) != '"' {return 0, scan_fail(s, "expected object key")}
				key_end := scan_string(s, i) or_return
				i = skip_json_space(s, key_end)
				if byte_at(s, i) != ':' {return 0, scan_fail(s, "expected \":\"")}
				i += 1
			}
			value_end := scan_value(s, i, depth + 1) or_return
			i = skip_json_space(s, value_end)
			if byte_at(s, i) == ',' {
				i = skip_json_space(s, i + 1)
				continue
			}
			if byte_at(s, i) == close {return i + 1, true}
			return 0, scan_unexpected(s, i)
		}
	}
	token_end, found := scan_token(s, i)
	if !found {return 0, scan_unexpected(s, i)}
	return token_end, true
}

// Top-level members and the element texts of "states".
split_trace :: proc(s: ^Scanner) -> (trace: Trace_Spans, ok: bool) {
	trace.text = s.text
	i := skip_json_space(s, 0)
	if byte_at(s, i) != '{' {return trace, scan_fail(s, "trace is not a JSON object")}
	i = skip_json_space(s, i + 1)
	members := make([dynamic]Trace_Member)
	states := make([dynamic]string)
	has_states_array := false
	if byte_at(s, i) != '}' {
		for {
			if byte_at(s, i) != '"' {return trace, scan_fail(s, "expected object key")}
			key_end := scan_string(s, i) or_return
			key_value, key_err := json_loads(s.text[i:key_end])
			key, is_string := key_value.(string)
			if key_err.kind != "" || !is_string {return trace, scan_fail(s, "bad object key")}
			v := skip_json_space(s, key_end)
			if byte_at(s, v) != ':' {return trace, scan_fail(s, "expected \":\"")}
			v = skip_json_space(s, v + 1)
			v_end: int
			if key == "states" && !has_states_array && byte_at(s, v) == '[' {
				j := skip_json_space(s, v + 1)
				if byte_at(s, j) != ']' {
					for {
						e := scan_value(s, j, 2) or_return
						append(&states, s.text[j:e])
						j = skip_json_space(s, e)
						if byte_at(s, j) == ',' {
							j = skip_json_space(s, j + 1)
							continue
						}
						if byte_at(s, j) == ']' {break}
						return trace, scan_unexpected(s, j)
					}
				}
				v_end = j + 1
				has_states_array = true
			} else {
				v_end = scan_value(s, v, 1) or_return
			}
			append(&members, Trace_Member{key, i, v, v_end})
			i = skip_json_space(s, v_end)
			if byte_at(s, i) == ',' {
				i = skip_json_space(s, i + 1)
				continue
			}
			if byte_at(s, i) == '}' {
				i += 1
				break
			}
			return trace, scan_unexpected(s, i)
		}
	} else {
		i += 1
	}
	if skip_json_space(s, i) != len(s.text) {return trace, scan_fail(s, "trailing data after the trace")}
	seen := make(map[string]bool)
	states_member := -1
	for m, index in members {
		if m.key in seen {
			return trace, scan_fail(s, strings.concatenate({"duplicate top-level key \"", m.key, "\""}))
		}
		seen[m.key] = true
		if m.key == "states" {states_member = index}
	}
	if states_member < 0 || !has_states_array {
		return trace, scan_fail(s, "Missing states")
	}
	trace.members, trace.states = members[:], states[:]
	return trace, true
}

// Pure. err is the message after "Cannot shrink TRACE: ".
shrink_scan :: proc(text: string) -> (trace: Trace_Spans, err: string) {
	s := Scanner{text = text}
	result, ok := split_trace(&s)
	if !ok {return {}, s.err}
	return result, ""
}

// -?[0-9]+, whole text
is_decimal :: proc(s: string) -> bool {
	digits := s[1:] if len(s) > 0 && s[0] == '-' else s
	if len(digits) == 0 {return false}
	for c in transmute([]byte)digits {
		if !is_ascii_digit(c) {return false}
	}
	return true
}

// The value of a decimal text is below n (n is positive); any size.
decimal_below :: proc(raw: string, n: int) -> bool {
	if raw[0] == '-' {return true}
	digits := raw
	for len(digits) > 1 && digits[0] == '0' {digits = digits[1:]}
	limit := fmt.aprintf("%d", n)
	if len(digits) != len(limit) {return len(digits) < len(limit)}
	return digits < limit
}

// Pure. The trace with its first n states, spliced from the original text.
shrink_prefix :: proc(trace: Trace_Spans, n: int) -> string {
	out := strings.builder_make()
	strings.write_byte(&out, '{')
	written := 0
	for m in trace.members {
		if m.key == "loop" {
			// loop is the index of the state the lasso returns to: it needs loop < n.
			raw := trace.text[m.value_start:m.value_end]
			if is_decimal(raw) && !decimal_below(raw, n) {continue}
		}
		if written > 0 {strings.write_byte(&out, ',')}
		written += 1
		if m.key == "states" {
			strings.write_string(&out, trace.text[m.start:m.value_start])
			strings.write_byte(&out, '[')
			for state, i in trace.states[:n] {
				if i > 0 {strings.write_byte(&out, ',')}
				strings.write_string(&out, state)
			}
			strings.write_byte(&out, ']')
		} else {
			strings.write_string(&out, trace.text[m.start:m.value_end])
		}
	}
	strings.write_string(&out, "}\n")
	return strings.to_string(out)
}

Verdict :: struct {
	fails:              bool,
	step, action, kind: string,
}

// Parse the text after the exact probe path and " step " have matched.
parse_diagnostic :: proc(line: string) -> (verdict: Verdict, ok: bool) {
	run_end :: proc(s: string, at: int) -> int {
		i := at
		for i < len(s) {
			r, n := utf8.decode_rune_in_string(s[i:])
			if is_js_space(r) {break}
			i += n
		}
		return i
	}
	i := 0
	for i < len(line) && is_ascii_digit(line[i]) {i += 1}
	if i == 0 || !strings.has_prefix(line[i:], " action ") {return}
	step := line[:i]
	for len(step) > 1 && step[0] == '0' {step = step[1:]}
	i += len(" action ")
	end := run_end(line, i)
	if end == i {return}
	verdict = Verdict{fails = true, step = step, action = line[i:end], kind = "LEGACY"}
	if strings.has_prefix(line[end:], " kind ") {
		k := end + len(" kind ")
		last := k
		for last < len(line) && is_word_byte(line[last]) {last += 1}
		if last > k {verdict.kind = line[k:last]}
	}
	return verdict, true
}

dump_verdict :: proc(v: Verdict) -> string {
	if !v.fails {return "{\"fails\":false}"}
	return strings.concatenate({"{\"fails\":true,\"step\":", v.step, ",\"action\":", json_quote(v.action), ",\"kind\":", json_quote(v.kind), "}"})
}

Shrink_Run :: struct {
	trace:            Trace_Spans,
	runner, case_file: string,
	err:              string, // the text after "Error: "
	// lifetime: owned by cmd_shrink; reset after every probe.
	scratch:          virtual.Arena,
}

// One run of the runner on the first n states.
probe_once :: proc(s: ^Shrink_Run, n: int) -> (verdict: Verdict, ok: bool) {
	keep := context.allocator
	defer virtual.arena_free_all(&s.scratch)
	context.allocator = virtual.arena_allocator(&s.scratch)
	state := Fatal_Allocator{backing = context.allocator}
	context.allocator = fatal_allocator(&state)
	if err := write_in_place(s.case_file, shrink_prefix(s.trace, n)); err.kind != "" {
		s.err = strings.clone(err.message, keep)
		return
	}
	child, spawn_err := run_captured({s.runner, s.case_file})
	if spawn_err.kind != "" {
		s.err = strings.clone(spawn_err.message, keep)
		return
	}
	if child.status == 0 {return Verdict{}, true}
	stderr := universal_newlines(decode_utf8_replace(child.stderr))
	head := strings.concatenate({s.case_file, " step "})
	line := ""
	found := false
	rest := stderr
	for {
		cut := strings.index_byte(rest, '\n')
		current := rest if cut < 0 else rest[:cut]
		if strings.has_prefix(current, head) {
			line, found = current, true
			break
		}
		if cut < 0 {break}
		rest = rest[cut + 1:]
	}
	if child.status != 1 || !found {
		status := fmt.aprintf("%d", child.status) if child.status >= 0 else "null"
		s.err = strings.concatenate({"Runner crashed or failed without a step diagnostic (status ", status, "):\n", stderr}, keep)
		return
	}
	d, parsed := parse_diagnostic(line[len(head):])
	if !parsed {
		s.err = strings.concatenate({"Unparseable step diagnostic: ", line}, keep)
		return
	}
	return Verdict{true, strings.clone(d.step, keep), strings.clone(d.action, keep), strings.clone(d.kind, keep)}, true
}

// Two probes per prefix; they must agree exactly.
probe :: proc(s: ^Shrink_Run, n: int) -> (verdict: Verdict, ok: bool) {
	a := probe_once(s, n) or_return
	b := probe_once(s, n) or_return
	if a != b {
		s.err = fmt.aprintf("Nondeterministic failure at prefix %d: %s vs %s", n, dump_verdict(a), dump_verdict(b))
		return
	}
	return a, true
}

shrink_bisect :: proc(s: ^Shrink_Run, output: string) -> bool {
	lo, hi := 1, len(s.trace.states)
	whole := probe(s, hi) or_return
	if !whole.fails {
		s.err = "Trace passes replay"
		return false
	}
	if whole.kind == "PARSE" || whole.kind == "BAD_TRACE" {
		s.err = strings.concatenate({"Refusing to shrink: the trace is malformed (step ", whole.step, " action ", whole.action, " kind ", whole.kind, "), not a step failure"})
		return false
	}
	for lo < hi {
		mid := (lo + hi) / 2
		verdict := probe(s, mid) or_return
		if verdict.fails {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	final := probe(s, hi) or_return
	if !final.fails || final.step != fmt.aprintf("%d", hi - 1) {
		s.err = fmt.aprintf("Minimal prefix of %d states does not fail at its last state (%s)", hi, dump_verdict(final))
		return false
	}
	if final.kind != whole.kind || final.action != whole.action {
		s.err = strings.concatenate({"Minimal prefix fails differently from the input (", dump_verdict(final), " vs ", dump_verdict(whole), ")"})
		return false
	}
	if err := publish_exclusive(output, transmute([]byte)shrink_prefix(s.trace, hi)); err.kind != "" {
		s.err = err.message
		return false
	}
	os.write_string(os.stdout, fmt.aprintf("First failing step %d\n", hi - 1))
	os.write_string(os.stdout, strings.concatenate({"Failure: action ", final.action, " kind ", final.kind, "\n"}))
	return true
}

shrink_error :: proc(message: string) -> int {
	write_stderr(strings.concatenate({"Error: ", message, "\n"}))
	return EXIT_FAILURE
}

// Validate the trace before preparing storage or building the implicit runner.
shrink_input :: proc(trace: string) -> (spans: Trace_Spans, code: int) {
	data, read_err := read_file(trace)
	if read_err.kind != "" {return {}, shrink_error(read_err.message)}
	scanned, scan_err := shrink_scan(decode_utf8_replace(data))
	if scan_err != "" {return {}, shrink_error(strings.concatenate({"Cannot shrink ", trace, ": ", scan_err}))}
	if len(scanned.states) == 0 {return {}, shrink_error("Missing states")}
	return scanned, 0
}

cmd_shrink :: proc(trace, output, runner: string) -> int {
	spans, code := shrink_input(trace)
	if code != 0 {return code}
	if link_code := link_for_operands(output); link_code != 0 {return link_code}
	return shrink_with_runner(spans, output, runner)
}

shrink_with_runner :: proc(spans: Trace_Spans, output, runner: string) -> int {
	os.unset_env("RAVEN_PREPARE_CALLBACK")
	out, code := use_output()
	if code != 0 {return code}
	directory, err := make_scratch(out.dir, "shrink.")
	if err.kind != "" {return shrink_error(err.message)}
	run := new(Shrink_Run)
	run.trace, run.runner, run.case_file = spans, runner, join_path(directory, "case.json")
	if arena_err := virtual.arena_init_growing(&run.scratch); arena_err != nil {out_of_memory()}
	ok := shrink_bisect(run, output)
	virtual.arena_destroy(&run.scratch)
	os.remove_all(directory)
	if !ok {return shrink_error(run.err)}
	return 0
}
