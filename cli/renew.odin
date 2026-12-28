package main

// `raven lean bindings --all`, `raven quint codegen --all` and `raven ir extract-* --all`:
// renew every generated file that `raven verify` would check.

import "core:fmt"
import "core:os"
import "core:strings"
import "../formal"

// The files a part writes, with their bytes before the renewal.
@(private = "file")
Written :: struct {
	path:    string,
	before:  []byte,
	existed: bool,
}

@(private = "file")
written_files :: proc(kind: formal.Part_Kind, part: formal.Part) -> []Written {
	paths := make([dynamic]string)
	#partial switch kind {
	case .Codegen:
		data, err := os.read_entire_file(part.path, context.allocator)
		if err == nil {
			m, _, _ := read_manifest(part.path, data)
			dir := dirname(part.path)
			for suffix in ([]string{"_types.gen.odin", "_adapter.gen.odin"}) {
				name := strings.concatenate({m.prefix, suffix})
				append(&paths, normalize_path(join_path(dir, name)))
			}
		}
	case:
		append(&paths, part.path)
	}
	out := make([]Written, len(paths))
	for path, i in paths {
		data, err := os.read_entire_file(path, context.allocator)
		out[i] = Written{path, data, err == nil}
	}
	return out
}

@(private = "file")
renew_steps :: proc(part: formal.Part, dir, raven: string) -> []Step {
	#partial switch part.kind {
	case .Bindings:
		return bindings_steps(part, dir, raven, false)
	case .Codegen:
		steps := make([]Step, 1)
		steps[0] = Step{argv = arguments(raven, "quint", "codegen", part.path)}
		return steps
	}
	argv := make([dynamic]string)
	command := "extract-lean" if part.lean else "extract-quint"
	append(&argv, raven, "ir", command)
	append(&argv, ..part.flags)
	append(&argv, "--module", part.module, part.source, "-o", part.path)
	steps := make([]Step, 1)
	steps[0] = Step{argv = argv[:]}
	return steps
}

@(private = "file")
run_steps :: proc(steps: []Step) -> (failed: bool, output: string) {
	for step in steps {
		env: []string
		if len(step.env) > 0 {env = env_with(step.env)}
		result, err := run_captured(step.argv, env)
		if err.kind != "" {return true, fmt.aprintf("%s: %s\n", step.argv[0], err.message)}
		if result.status != 0 {return true, strings.concatenate({string(result.stdout), string(result.stderr)})}
	}
	return false, ""
}

// lean chooses between the two extraction commands; args are the operands after --all.
cmd_renew :: proc(kind: formal.Part_Kind, lean: bool, args: []string) -> int {
	selection := make([dynamic]string)
	all := false
	for operand in args {
		if strings.has_prefix(operand, "-") {return fail(EXIT_USAGE, "unknown option %s", operand)}
		clean, code := selection_operand(operand)
		if code != 0 {return code}
		if clean == "." {
			all = true
			continue
		}
		append(&selection, clean)
	}
	if all {clear(&selection)}
	project, code := load_project(selection[:])
	if code != 0 {return code}
	parts := make([dynamic]formal.Part)
	for p in project.plan.parts {
		if p.kind == kind && (kind != .Extraction || p.lean == lean) {append(&parts, p)}
	}
	unresolved := 0
	for f in project.plan.unresolved {
		if f.of != kind {continue}
		if kind == .Extraction && strings.has_suffix(f.path, ".lean") != lean {continue}
		fmt.eprintfln("unresolved %s: %s", f.path, f.reason)
		unresolved += 1
	}
	if len(parts) == 0 {
		return fail(EXIT_FAILURE, "nothing to renew under %s", selection_text(selection[:]))
	}
	if code = build_paths("prepare"); code != 0 {return code}
	if !mkdir_p(".raven") {return fail(EXIT_FAILURE, "cannot create .raven")}
	if kind == .Bindings {
		if code = use_mise_lean(); code != 0 {return code}
	}
	exe, exe_err := os.get_executable_path(context.allocator)
	if exe_err != nil {return fail(EXIT_FAILURE, "cannot locate the running binary: %v", exe_err)}
	temporary, dir_err := os.make_directory_temp(".raven", "renew.", context.allocator)
	if dir_err != nil {return fail(EXIT_FAILURE, "cannot create a run directory under .raven: %v", dir_err)}
	dir := join_path(".raven", basename(temporary))
	defer os.remove_all(dir)
	for name in VERIFY_REMOVED_ENV {os.unset_env(name)}
	failed := 0
	for part, i in parts {
		files := written_files(kind, part)
		own := fmt.aprintf("%s/%03d", dir, i + 1)
		if !mkdir_p(own) {return fail(EXIT_FAILURE, "cannot create %s", own)}
		bad, output := run_steps(renew_steps(part, own, exe))
		if bad {
			fmt.eprint(output)
			fmt.eprintfln("failed %s", part.path)
			failed += 1
			continue
		}
		for file in files {
			data, err := os.read_entire_file(file.path, context.allocator)
			if err != nil {
				fail(EXIT_FAILURE, "cannot read renewed %s: %v", file.path, err)
				failed += 1
				continue
			}
			same := file.existed && string(data) == string(file.before)
			fmt.printfln("%s %s", "current" if same else "updated", file.path)
		}
	}
	return EXIT_FAILURE if failed > 0 || unresolved > 0 else 0
}
