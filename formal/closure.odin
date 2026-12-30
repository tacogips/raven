package formal

import "core:mem"
import "core:strings"

Reference_Kind :: enum {Import, Foreign, Load, Load_Directory}
Reference :: struct {
	kind: Reference_Kind,
	path: string,
}
Odin_References :: struct {
	list: []Reference, // owned by allocator, paths borrow text
	problem: string,
	runtime: string,
}

@(private)
reference_literal :: proc(t: Token) -> bool {
	return t.quote && t.text != "" && !strings.contains_any(t.text, "\\\x00\r\n")
}

@(private)
runtime_import :: proc(path: string) -> bool {
	switch path {
	case "core:bufio", "core:bytes", "core:crypto/sha2", "core:encoding/endian",
	     "core:encoding/hex", "core:encoding/json", "core:fmt", "core:hash",
	     "core:io", "core:math", "core:mem", "core:path/slashpath", "core:reflect",
	     "core:slice", "core:sort", "core:strconv", "core:strings", "core:sync",
	     "core:thread", "core:time", "core:unicode", "core:unicode/utf8",
	     "core:os", "core:mem/virtual", "base:builtin", "base:runtime", "base:intrinsics":
		return false
	}
	if strings.has_prefix(path, "core:container/") || strings.has_prefix(path, "core:math/") {return false}
	colon := strings.index_byte(path, ':')
	return colon >= 0 && has({"core", "base", "vendor", "shared"}, path[:colon])
}

@(private)
runtime_member :: proc(path: string, member: Token) -> bool {
	if member.quote {return true}
	if path == "core:os" {
		return !has({"args", "exit", "stdout", "stderr", "write_string", "write"}, member.text)
	}
	return member.text != "Arena" && !strings.has_prefix(member.text, "arena_")
}

odin_references :: proc(text: string, allocator: mem.Allocator) -> (out: Odin_References, err: mem.Allocator_Error) {
	list := tokens(text, .Odin, allocator) or_return
	defer delete(list)
	refs := make([dynamic]Reference, allocator) or_return
	defer delete(refs)
	Alias :: struct {name, path: string}
	aliases := make([dynamic]Alias, allocator) or_return
	defer delete(aliases)
	intrinsics := false
	result := Odin_References{}
	for t, i in list {
		if t.quote {continue}
		switch t.text {
		case "extra_linker_flags":
			result.problem = t.text
		case "foreign":
			if result.runtime == "" {
				result.runtime = "foreign import" if i+1 < len(list) && is_word(list[i+1], "import") else "foreign"
			}
		case "import":
			j := i + 1
			foreign_import := i > 0 && is_word(list[i-1], "foreign")
			alias := ""
			if j < len(list) && !list[j].quote && list[j].text != "{" {
				alias = list[j].text
				j += 1
			}
			if j == len(list) {
				result.problem = "import without a path"
				break
			}
			if foreign_import && is_word(list[j], "{") {
				j += 1
				for j < len(list) && !is_word(list[j], "}") {
					if !is_word(list[j], ",") {
						if !reference_literal(list[j]) {break}
						append(&refs, Reference{.Foreign, list[j].text}) or_return
					}
					j += 1
				}
				if j == len(list) || !is_word(list[j], "}") {result.problem = "foreign import with an unknown operand"}
			} else if reference_literal(list[j]) {
				path := list[j].text
				append(&refs, Reference{.Foreign if foreign_import else .Import, path}) or_return
				if !foreign_import {
					switch path {
					case "core:os", "core:mem/virtual":
						if alias == "" {alias = "os" if path == "core:os" else "virtual"}
						append(&aliases, Alias{alias, path}) or_return
					case "base:intrinsics":
						intrinsics = true
					}
					if runtime_import(path) && result.runtime == "" {result.runtime = path}
				}
			} else {
				result.problem = "import with an unknown operand"
			}
		case "#":
			if i+1 >= len(list) || list[i+1].quote {continue}
			directive := list[i+1].text
			switch directive {
			case "load", "load_hash", "exists", "load_directory":
				if i+4 >= len(list) || !is_word(list[i+2], "(") || !reference_literal(list[i+3]) ||
				   (!is_word(list[i+4], ")") && !is_word(list[i+4], ",")) {
					result.problem = directive
					break
				}
				kind := Reference_Kind.Load_Directory if directive == "load_directory" else .Load
				append(&refs, Reference{kind, list[i+3].text}) or_return
			}
		}
		if result.problem != "" {return result, nil}
	}
	if result.runtime == "" {
		scan: for t, i in list {
			if t.quote {continue}
			if intrinsics && t.text == "syscall" {
				result.runtime = "base:intrinsics syscall"
				break
			}
			if i+1 >= len(list) || !is_word(list[i+1], ".") {continue}
			for alias in aliases {
				if alias.name == t.text && (i+2 >= len(list) || runtime_member(alias.path, list[i+2])) {
					result.runtime = alias.path
					break scan
				}
			}
		}
	}
	result.list = make([]Reference, len(refs), allocator) or_return
	copy(result.list, refs[:])
	return result, nil
}

lean_reads_outside :: proc(text: string, allocator: mem.Allocator) -> (word: string, err: mem.Allocator_Error) {
	list := tokens(text, .Lean, allocator) or_return
	defer delete(list)
	for t in list {
		if t.quote {
			// The lexer gives us one token even when braces contain Lean terms.
			if t.start > 0 && text[t.start-1] == '!' && strings.contains(t.text, "{") {
				return "string interpolation", nil
			}
			continue
		}
		if strings.contains(t.text, "«") || strings.contains(t.text, "»") {
			return "quoted identifier", nil
		}
		if has({"include_str", "IO", "EIO", "BaseIO", "System", "FS", "initialize",
		                  "builtin_initialize", "load_dynlib", "extern"}, t.text) {
			return t.text, nil
		}
	}
	return "", nil
}

// Imports borrow text. Unrecognized syntax is reported to the caller as uncertain.
lean_source_imports :: proc(text: string, allocator: mem.Allocator) -> ([]string, bool, mem.Allocator_Error) {
	list, err := tokens(text, .Lean, allocator)
	if err != nil {return nil, false, err}
	defer delete(list)
	paths, paths_err := make([dynamic]string, allocator)
	if paths_err != nil {return nil, false, paths_err}
	defer delete(paths)
	for t, i in list {
		if !is_word(t, "import") {continue}
		j := i+1
		if j < len(list) && is_word(list[j], "all") {j += 1}
		if j >= len(list) || list[j].quote || len(list[j].text) == 0 || !word_byte(list[j].text[0], .Lean) {
			return nil, false, nil
		}
		start := list[j].start
		end := start + len(list[j].text)
		for j+1 < len(list) && is_word(list[j+1], ".") {
			if j+2 >= len(list) || list[j+1].start != end || list[j+2].start != end+1 ||
			   list[j+2].quote || len(list[j+2].text) == 0 || !word_byte(list[j+2].text[0], .Lean) {
				return nil, false, nil
			}
			end = list[j+2].start + len(list[j+2].text)
			j += 2
		}
		_, push_err := append(&paths, text[start:end])
		if push_err != nil {return nil, false, push_err}
	}
	out, out_err := make([]string, len(paths), allocator)
	if out_err != nil {return nil, false, out_err}
	copy(out, paths[:])
	return out, true, nil
}

// The returned slice is owned by the allocator. Names borrow text.
program_words :: proc(text: string, allocator: mem.Allocator) -> (system: []string, timestamp: bool, err: mem.Allocator_Error) {
	// Tokens borrow text, so a text without these words has none of them.
	if !strings.contains(text, "system:") && !strings.contains(text, "ODIN_COMPILE_TIMESTAMP") {return nil, false, nil}
	list := tokens(text, .Odin, allocator) or_return
	defer delete(list)
	count := 0
	has_timestamp := false
	for token in list {
		if token.quote && len(token.text) > len("system:") && strings.has_prefix(token.text, "system:") {count += 1}
		if !token.quote && token.text == "ODIN_COMPILE_TIMESTAMP" {has_timestamp = true}
	}
	names := make([]string, count, allocator) or_return
	i := 0
	for token in list {
		if token.quote && len(token.text) > len("system:") && strings.has_prefix(token.text, "system:") {
			names[i] = token.text[len("system:"):]
			i += 1
		}
	}
	return names, has_timestamp, nil
}
