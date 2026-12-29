package formal

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

Verdict_Status :: enum {No_Verdict, Holds, Violated, Undefined}
Verdict :: struct {
	status: Verdict_Status,
	states: int,
	invariant: string,
	trace: Quint_Array,
	reason: string,
}

// The exit code and a complete result file must agree before a verdict exists.
quint_verdict :: proc(code: int, text: string, names: []string, simulator := false, definedness := false) -> Verdict {
	data, ok := quint_json_parse(text)
	if !ok {return {reason = "missing or unreadable Quint result"}}
	if !result_has_no_errors(data) {return {reason = "Quint reported errors"}}
	status := qstr(data, "status")
	switch status {
	case "ok":
		if code != 0 {return {reason = "Quint exit code contradicts status ok"}}
		if value, present := data["violated"]; present {
			names_reported, valid := value.(Quint_Array)
			if !valid || len(names_reported) != 0 {return {reason = "Quint reported violated invariants with status ok"}}
		}
		if simulator {return {status = .Holds}}
		states, parsed := strconv.parse_int(qnum(data, "exploredStates"), 10)
		if !parsed || states <= 0 {return {reason = "Veil reported no initial state or omitted the state count"}}
		return {status = .Holds, states = states}
	case "violation":
		if code != 1 {return {reason = "Quint exit code contradicts status violation"}}
		trace, has_trace := data["trace"].(Quint_Array)
		if !has_trace || len(trace) == 0 {return {reason = "Quint reported a violation without a trace"}}
		for state in trace {
			if _, valid := ir_state(state.(Quint_Object) or_else nil); !valid {return {reason = "Quint reported a malformed trace"}}
		}
		verdict := Verdict{status = .Violated, states = len(trace), trace = trace}
		if simulator {
			if len(names) != 1 {return {reason = "expected exactly one simulator invariant"}}
			verdict.invariant = names[0]
			if value, present := data["violated"]; present {
				reported, valid := value.(Quint_Array)
				if !valid || len(reported) != 1 || (reported[0].(string) or_else "") != verdict.invariant {
					return {reason = "Quint named an unexpected simulator invariant"}
				}
			}
			return verdict
		}
		violated, named := data["violated"].(Quint_Array)
		if !named || len(violated) == 0 {return {reason = "Veil did not name the violated invariant"}}
		seen := make(map[string]bool)
		for value in violated {
			name, is_name := value.(string)
			if !is_name || !slice.contains(names, name) {return {reason = "Veil named an unexpected invariant"}}
			if seen[name] {return {reason = "Veil repeated a violated invariant"}}
			seen[name] = true
			if definedness && name == "raven_defined" {continue}
			if verdict.invariant == "" {verdict.invariant = name}
		}
		if verdict.invariant == "" {verdict.status, verdict.invariant = .Undefined, "raven_defined"}
		return verdict
	}
	return {reason = "Quint did not report a verdict"}
}

@(private)
result_has_no_errors :: proc(data: Quint_Object) -> bool {
	if _, present := data["errors"]; !present {return true}
	errors, ok := data["errors"].(Quint_Array)
	return ok && len(errors) == 0
}

Quint_Message :: struct {
	errors: []string,
	message: string,
}

quint_message :: proc(text: string) -> Quint_Message {
	data, ok := quint_json_parse(text)
	if !ok {return {}}
	lines := make([dynamic]string)
	errors := data["errors"].(Quint_Array) or_else nil
	for entry in errors {
		item, object := entry.(Quint_Object)
		if !object {continue}
		explanation := qstr(item, "explanation")
		if explanation == "" {continue}
		locations := item["locs"].(Quint_Array) or_else nil
		if len(locations) > 0 {
			loc := locations[0].(Quint_Object) or_else nil
			start := loc["start"].(Quint_Object) or_else nil
			line, has_line := strconv.parse_int(qnum(start, "line"), 10)
			column, has_column := strconv.parse_int(qnum(start, "col"), 10)
			if source := qstr(loc, "source"); source != "" && has_line && has_column &&
			   line >= 0 && column >= 0 && line < max(int) && column < max(int) {
				explanation = fmt.aprintf("%s:%d:%d: %s", source, line+1, column+1, explanation)
			}
		}
		append(&lines, explanation)
	}
	return {lines[:], qstr(data, "message")}
}

@(private)
quint_literal :: proc(value: string) -> (string, bool) {
	// Quint's quoted strings have no escape syntax.
	if strings.contains_any(value, "\"\r\n") {return "", false}
	return strings.concatenate({"\"", value, "\""}), true
}

verdict_trace :: proc(verdict: Verdict) -> string {
	out := strings.builder_make()
	for value, i in verdict.trace {
		lines, ok := ir_state(value.(Quint_Object))
		if !ok {return ""}
		fmt.sbprintf(&out, "[State %d]\n", i)
		for line in lines {fmt.sbprintf(&out, "%s\n", line)}
	}
	return strings.to_string(out)
}
