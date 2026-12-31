package main

// Lean-side audits, run through the real Lean elaborator and kernel.
//
// Isolation. The audited file is never modified and nothing is appended to it. Its text
// is compiled on its own to an .olean. A separate audit program (Audit.lean, embedded
// here, never influenced by the file) then reads the module data without running
// initializers, replays declarations through the kernel, checks for prohibited dependencies
// and reports through a result file that it writes after the user's code has finished.
// Standard output is never parsed. implemented_by, extern and csimp are rejected;
// partial def is accepted.

import "core:fmt"
import "core:os"
import "core:strings"
import "../reuse"
import rule "../reuse/rule"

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

audit_lean_command :: proc() -> string {
	lean := os.get_env_alloc("RAVEN_TOOL_LEAN", context.allocator)
	return "lean" if lean == "" else lean
}

audit_compile :: proc(directory, source_root, source, file, mode: string, modules := "", c_file := "") -> (result: Json_Data, printed: string, code: int) {
	olean := join_path(directory, AUDIT_MODULE + ".olean")
	lean, lean_path, path_env := audit_environment(directory)
	compile_extra := [2]string{strings.concatenate({"LEAN_PATH=", lean_path}), path_env}
	arg_count := 2 if path_env != "" else 1
	args := [8]string{lean, "-DwarningAsError=true", strings.concatenate({"--root=", source_root}), "-o", olean, "", "", ""}
	n := 5
	if c_file != "" {
		args[n], args[n + 1] = "-c", c_file
		n += 2
	}
	args[n] = source
	output, step_code := audit_step(args[:n + 1], env_with(compile_extra[:arg_count]), olean, "compiling", file)
	if step_code != 0 {return nil, "", step_code}
	value, audit_code := audit_artifact(directory, file, mode, modules)
	return value, output, audit_code
}

audit_environment :: proc(directory: string) -> (lean, lean_path, path_env: string) {
	lean = audit_lean_command()
	lean_path = os.get_env_alloc("LEAN_PATH", context.allocator)
	lean_path = fmt.aprintf("%s%c%s", directory, PATH_SEP, lean_path) if lean_path != "" else directory
	// Lean.findSysroot can invoke lean --print-prefix inside the audit.
	if has_path_separator(lean) {
		path_env = audit_path_env(dirname(absolute(lean)))
	}
	return
}

audit_artifact :: proc(directory, file, mode, modules: string) -> (result: Json_Data, code: int) {
	olean := join_path(directory, AUDIT_MODULE + ".olean")
	source_program := join_path(directory, "Audit.lean")
	result_path := join_path(directory, "result.json")
	lean, lean_path, path_env := audit_environment(directory)
	arg_count := 2 if path_env != "" else 1

	at := Audit_Inputs{directory, modules}
	own, eligible := audit_result_key(at, olean)
	lock: reuse.File_Lock
	if eligible {lock, eligible = audit_result_lock(audit_results_dir, own)}
	defer reuse.file_unlock(&lock)
	if eligible {
		if cached, found := audit_result_lookup(audit_results_dir, own, at); found {
			if value, err := json_loads(cached); err.kind == "" {return value, 0}
		}
	}

	audit_extra := [2]string{strings.concatenate({"RAVEN_AUDIT_LEAN_PATH=", lean_path}), path_env}
	env := env_with(audit_extra[:arg_count], {"LEAN_PATH", "LEAN_SYSROOT"})
	native := Audit_Program{}
	if audit_results_dir == "" || !os.is_file(join_path(audit_results_dir, "no-program")) {
		native = audit_program_open(lean, audit_results_dir)
	}
	defer audit_program_close(&native)
	if native.program.path != "" {
		child, spawn_err := run_captured({native.program.path, mode, olean, AUDIT_MODULE, result_path}, env)
		if spawn_err.kind == "" && child.status == 0 {
			text, read_err := read_text_file(result_path)
			if read_err.kind == "" {
				value, parse_err := json_loads(text)
				if parse_err.kind == "" {
					if eligible {audit_save_result(own, at, result_path, text)}
					return value, 0
				}
			}
		}
		os.remove(result_path)
		os.remove(strings.concatenate({result_path, ".inputs"}))
	}
	if err := publish_files({{source_program, AUDIT_PROGRAM}}); err.kind != "" {
		return nil, report_uncaught(err)
	}
	if _, step_code := audit_step({lean, "--run", source_program, mode, olean, AUDIT_MODULE, result_path},
		env, result_path, "auditing", file); step_code != 0 {
		return nil, step_code
	}
	text, text_err := read_text_file(result_path)
	if text_err.kind != "" {return nil, report_uncaught(text_err)}
	value, json_err := json_loads(text)
	if json_err.kind != "" {return nil, report_uncaught(json_err)}
	if eligible {audit_save_result(own, at, result_path, text)}
	return value, 0
}

audit_save_result :: proc(own: rule.Digest, at: Audit_Inputs, result, text: string) {
	inputs, err := read_text_file(strings.concatenate({result, ".inputs"}))
	if err.kind == "" {audit_result_store(audit_results_dir, own, at, inputs, text)}
}

audit_path_env :: proc(dir: string) -> string {
	path, set := os.lookup_env_alloc("PATH", context.allocator)
	if !set {path = "/bin:/usr/bin"}
	return fmt.aprintf("PATH=%s%c%s", dir, PATH_SEP, path)
}

audit_step :: proc(argv, env: []string, product, what, file: string) -> (string, int) {
	child, spawn_err := run_captured(argv, env)
	if spawn_err.kind != "" {return "", report_uncaught(spawn_err)}
	stdout, stdout_err := decode_output(child.stdout)
	if stdout_err.kind != "" {return "", report_uncaught(stdout_err)}
	stderr, stderr_err := decode_output(child.stderr)
	if stderr_err.kind != "" {return "", report_uncaught(stderr_err)}
	if child.status != 0 || !os.exists(product) {
		return "", audit_fail("Lean failed while ", what, " ", file, ":\n", stdout, stderr)
	}
	return strings.concatenate({stdout, stderr}), 0
}

audit_take :: proc(directory, olean: string) -> bool {
	stem := strings.trim_suffix(olean, ".olean")
	for suffix in LEAN_SPLIT_SUFFIXES {
		if path_lexists(strings.concatenate({stem, suffix})) && !lean_copy(strings.concatenate({stem, suffix}), join_path(directory, strings.concatenate({AUDIT_MODULE, suffix}))) {
			return false
		}
	}
	return lean_copy(olean, join_path(directory, AUDIT_MODULE + ".olean"))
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

run_audit :: proc(file, mode, modules: string) -> (result: Json_Data, code: int) {
	directory, dir_code := audit_directory()
	if dir_code != 0 {return nil, dir_code}
	defer os.remove_all(directory)
	content, read_err := read_file(file)
	if read_err.kind != "" {return nil, report_uncaught(read_err)}
	source := join_path(directory, AUDIT_MODULE + ".lean")
	if err := publish_files({{source, string(content)}}); err.kind != "" {return nil, report_uncaught(err)}
	value, _, audit_code := audit_compile(directory, directory, source, file, mode, modules)
	return value, audit_code
}

// "\n  ".join(problems); ok is false unless every entry is a string.
join_problems :: proc(value: Json_Data) -> (text: string, ok: bool) {
	list := value.(Json_List) or_return
	parts := make([]string, len(list))
	for item, i in list {parts[i] = item.(string) or_return}
	return strings.join(parts, "\n  "), true
}

// The former audit_axioms.py. mode, file and out are empty when the argument is absent.
audit_file :: proc(mode, file, out: string, select_tool := false, modules := "") -> int {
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
	value, code := run_audit(file, mode, modules)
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
