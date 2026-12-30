package main

// Lean-side audits, run through the real Lean elaborator and kernel.
//
// Isolation. The audited file is never modified and nothing is appended to it. Its text
// is compiled on its own to an .olean. A separate audit program (Audit.lean, embedded
// here, never influenced by the file) then reads the module data without running
// initializers, replays every declaration through the kernel, checks every declaration
// and reports through a result file that it writes after the user's code has finished.
// Standard output is never parsed. implemented_by, extern and csimp are rejected;
// partial def is accepted.

import "core:os"
import "core:strings"

AUDIT_PROGRAM :: #load("../lean-odin/Audit.lean", string)

audit_fail :: proc(message: ..string) -> int {
	text := strings.concatenate(message)
	write_stderr(strings.concatenate({"audit: ", text, "\n"}))
	return EXIT_FAILURE
}

decode_output :: proc(data: []byte) -> (string, Text_Error) {
	text, err := decode_utf8_strict(data)
	if err.kind != "" {return "", err}
	return universal_newlines(text), {}
}

// Import the artifact under a private name so the audit search path does not
// shadow imports that share the entry module's root package.
AUDIT_MODULE :: "RavenAudited"

audit_compile :: proc(directory, source_root, source, file, mode: string) -> (result: Json_Data, code: int) {
	olean := join_path(directory, AUDIT_MODULE + ".olean")
	program := join_path(directory, "Audit.lean")
	result_path := join_path(directory, "result.json")
	if err := publish_files({{program, AUDIT_PROGRAM}}); err.kind != "" {
		return nil, report_uncaught(err)
	}
	lean := os.get_env_alloc("RAVEN_TOOL_LEAN", context.allocator)
	if lean == "" {lean = "lean"}
	lean_path := os.get_env_alloc("LEAN_PATH", context.allocator)
	if lean_path != "" {lean_path = strings.concatenate({directory, ":", lean_path})} else {lean_path = directory}
	extra := make([dynamic]string)
	append(&extra, strings.concatenate({"LEAN_PATH=", lean_path}))
	// Lean.findSysroot can invoke lean --print-prefix inside the audit.
	if strings.contains_rune(lean, '/') {
		head := lean[:strings.last_index_byte(lean, '/') + 1]
		if len(strings.trim_right(head, "/")) > 0 {head = strings.trim_right(head, "/")}
		path, set := os.lookup_env_alloc("PATH", context.allocator)
		if !set {path = "/bin:/usr/bin"}
		append(&extra, strings.concatenate({"PATH=", head, ":", path}))
	}
	env := env_with(extra[:])

	steps := [2]struct {
		argv:    []string,
		what:    string,
		product: string,
	} {
		{{lean, "-DwarningAsError=true", strings.concatenate({"--root=", source_root}), "-o", olean, source}, "compiling", olean},
		{{lean, "--run", program, mode, olean, AUDIT_MODULE, result_path}, "auditing", result_path},
	}
	for step in steps {
		child, spawn_err := run_captured(step.argv, env)
		if spawn_err.kind != "" {return nil, report_uncaught(spawn_err)}
		stdout, stdout_err := decode_output(child.stdout)
		if stdout_err.kind != "" {return nil, report_uncaught(stdout_err)}
		stderr, stderr_err := decode_output(child.stderr)
		if stderr_err.kind != "" {return nil, report_uncaught(stderr_err)}
		if child.status != 0 || !os.exists(step.product) {
			return nil, audit_fail("Lean failed while ", step.what, " ", file, ":\n", stdout, stderr)
		}
	}
	text, text_err := read_text_file(result_path)
	if text_err.kind != "" {return nil, report_uncaught(text_err)}
	value, json_err := json_loads(text)
	if json_err.kind != "" {return nil, report_uncaught(json_err)}
	return value, 0
}

audit_directory :: proc() -> (directory: string, code: int) {
	out := remembered_output
	if !output_created {
		followed, err := follow_output()
		if err.kind != "" {return "", report_uncaught(err)}
		out = followed
	}
	parent := join_path(out.dir, "audit")
	if err := make_directories(parent); err.kind != "" {return "", report_uncaught(err)}
	scratch, err := make_scratch(parent, "run.")
	if err.kind != "" {return "", report_uncaught(err)}
	return absolute(scratch), 0
}

run_audit :: proc(file, mode: string) -> (result: Json_Data, code: int) {
	directory, dir_code := audit_directory()
	if dir_code != 0 {return nil, dir_code}
	defer os.remove_all(directory)
	content, read_err := read_file(file)
	if read_err.kind != "" {return nil, report_uncaught(read_err)}
	source := join_path(directory, AUDIT_MODULE + ".lean")
	if err := publish_files({{source, string(content)}}); err.kind != "" {return nil, report_uncaught(err)}
	return audit_compile(directory, directory, source, file, mode)
}

// "\n  ".join(problems); ok is false unless every entry is a string.
join_problems :: proc(value: Json_Data) -> (text: string, ok: bool) {
	list := value.(Json_List) or_return
	parts := make([]string, len(list))
	for item, i in list {parts[i] = item.(string) or_return}
	return strings.join(parts, "\n  "), true
}

// The former audit_axioms.py. mode, file and out are empty when the argument is absent.
audit_file :: proc(mode, file, out: string, select_tool := false) -> int {
	if file == "" {
		return audit_fail("usage: audit_axioms.py axioms FILE | defs FILE | exports FILE OUT.json")
	}
	switch mode {
	case "axioms", "defs":
	case "exports":
		if out == "" {return audit_fail("exports needs OUT.json")}
		if code := link_for_operands(out); code != 0 {return code}
	case:
		return audit_fail("unknown mode ", mode)
	}
	if select_tool {
		if code := use_mise_lean(); code != 0 {return code}
	}
	value, code := run_audit(file, mode)
	if code != 0 {return code}
	exports, result_code := validate_audit(value, mode, file)
	if result_code != 0 || mode != "exports" {return result_code}
	text := audit_exports_text(exports)
	if err := encode_error(text); err.kind != "" {return report_uncaught(err)}
	if err := publish_files({{out, text}}); err.kind != "" {return report_uncaught(err)}
	return 0
}

audit_exports_text :: proc(exports: Json_Data) -> string {
	return strings.concatenate({json_dumps(exports, 2), "\n"})
}

validate_audit :: proc(value: Json_Data, mode, file: string) -> (exports: Json_Data, code: int) {
	malformed :: proc() -> int {return audit_fail("the audit result is malformed")}
	result, is_dict := value.(Json_Dict)
	if !is_dict {return nil, malformed()}
	problems, has_problems := json_get(result, "problems")
	problems_list, problems_is_list := problems.(Json_List)
	if !has_problems || !problems_is_list {return nil, malformed()}
	if len(problems_list) > 0 {
		joined, ok := join_problems(problems)
		if !ok {return nil, malformed()}
		label := "axiom"
		if mode == "defs" {label = "definition"}
		if mode == "exports" {label = "export"}
		return nil, audit_fail(label, " audit failed:\n  ", joined)
	}
	if mode == "exports" || mode == "bindings" {
		table, has_exports := json_get(result, "exports")
		if _, exports_is_list := table.(Json_List); !has_exports || !exports_is_list {return nil, malformed()}
		exports = table
		if mode == "exports" {return exports, 0}
	}
	count :: proc(result: Json_Dict, key: string) -> (string, bool) {
		value, found := json_get(result, key)
		if !found {return "", false}
		n, is_int := value.(Json_Number_Int)
		if !is_int || len(n) == 0 || strings.has_prefix(string(n), "-") {return "", false}
		return string(n), true
	}
	theorems_text: string
	declarations, has_declarations := count(result, "declarations")
	require_theorems := mode != "defs"
	if require_theorems {
		raw, found := json_get(result, "theorems")
		if !found {return nil, malformed()}
		if f, is_float := raw.(f64); is_float && f == 0 {
			return nil, audit_fail(file, " declares no theorems; nothing is proved")
		}
		text, ok := count(result, "theorems")
		if !ok {return nil, malformed()}
		if text == "0" {return nil, audit_fail(file, " declares no theorems; nothing is proved")}
		theorems_text = text
	}
	if !has_declarations {return nil, malformed()}
	success: string
	if require_theorems {
		success = strings.concatenate({"axiom audit ok: ", file, " (", declarations, " declarations, ", theorems_text, " theorems, only propext/Classical.choice/Quot.sound)\n"})
	} else {
		success = strings.concatenate({"definition audit ok: ", file, " (", declarations, " declarations, only propext/Classical.choice/Quot.sound)\n"})
	}
	if err := encode_error(success); err.kind != "" {return nil, report_uncaught(err)}
	return exports, write_stdout(success)
}
