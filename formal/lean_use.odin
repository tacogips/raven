package formal

import "core:mem"
import "core:strings"

Lean_Use :: struct {
	outside: string,
	effect:  string,
	runs:    string,
}

@(private = "file")
lean_quotes_closed :: proc(text: string) -> bool {
	rest := text
	for {
		start := strings.index(rest, "«")
		end := strings.index(rest, "»")
		if start < 0 {return end < 0}
		if end < start {return false}
		rest = rest[end+len("»"):]
	}
}

// lifetime: the result borrows text.
lean_use :: proc(text: string, allocator: mem.Allocator) -> (out: Lean_Use, err: mem.Allocator_Error) {
	list := tokens(text, .Lean, allocator) or_return
	defer delete(list)
	result: Lean_Use
	brace_string, implicit := false, false
	for t, i in list {
		prev, next: Token
		if i > 0 {prev = list[i-1]}
		if i+1 < len(list) {next = list[i+1]}
		if t.quote {
			if !t.interpolated && strings.contains(t.text, "{") {
				if i > 0 && is_word(prev, "!") {
					if result.outside == "" {result.outside = "string interpolation"}
				} else {
					brace_string = true
				}
			}
			continue
		}
		if result.outside == "" {
			switch {
			case t.text == "":
				result.outside = "string interpolation"
			case !lean_quotes_closed(t.text):
				result.outside = "quoted identifier"
			case t.text == "r" && t.start+1 < len(text) &&
			     (text[t.start+1] == '"' || text[t.start+1] == '#'):
				result.outside = "raw string"
			}
		}
		for j := 0; j < len(t.text); {
			start := j
			for j < len(t.text) && word_byte(t.text[j], .Odin) {j += 1}
			if j == start {j += 1; continue}
			word := t.text[start:j]
			if has({"throwError", "throwErrorAt", "logInfo", "logInfoAt", "logWarning", "logWarningAt",
			        "logError", "logErrorAt", "dbg_trace", "interpolatedStr"}, word) ||
			   (word == "trace" && is_word(next, "[")) {implicit = true}
			if result.outside == "" && has({"include_str", "initialize", "builtin_initialize", "load_dynlib", "extern"}, word) {
				result.outside = word
			}
			if result.effect == "" && has({"IO", "EIO", "BaseIO", "System", "FS"}, word) {result.effect = word}
			if result.runs != "" {continue}
			switch {
			case is_word(prev, "#") && prev.start+1 == t.start+start && !has({"print", "check"}, word):
				result.runs = text[prev.start:t.start+j]
			case has({"run_cmd", "run_elab", "run_meta", "run_tac", "by_elab", "elab", "elab_rules",
			          "macro", "macro_rules", "syntax", "declare_syntax_cat", "simproc", "dsimproc",
			          "native_decide", "implemented_by", "unsafe", "unsafeIO", "unsafeEIO", "unsafeBaseIO"}, word):
				result.runs = word
			case word == "native" && (is_word(prev, "+") || is_word(next, ":")):
				result.runs = word
			case has({"init", "builtin_init"}, word) && !prev.quote && has({"[", ",", "local", "scoped"}, prev.text):
				result.runs = word
			case has({"Lean", "Lake"}, word) && (is_word(prev, "import") ||
			     (i > 1 && is_word(prev, "all") && is_word(list[i-2], "import"))):
				result.runs = word
			}
		}
	}
	if result.outside == "" && brace_string && implicit {result.outside = "string interpolation"}
	return result, nil
}

lean_reads_outside :: proc(text: string, allocator: mem.Allocator) -> (word: string, err: mem.Allocator_Error) {
	use := lean_use(text, allocator) or_return
	return use.outside if use.outside != "" else use.effect, nil
}
