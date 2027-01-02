package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "../formal"
import "../reuse"
import rule "../reuse/rule"

BUILDS_TESTS_USAGE :: "raven builds tests [--list | --run] [NAME...] [-- -threads:N -seed:N]"

Shared_Test_Setting :: enum {Normal, Off, Require}

shared_test_setting :: proc() -> (Shared_Test_Setting, string) {
	switch os.get_env_alloc("RAVEN_SHARED_TESTS", context.allocator) {
	case "": return .Normal, ""
	case "off": return .Off, ""
	case "require": return .Require, ""
	}
	return .Normal, "RAVEN_SHARED_TESTS must be off, require, or unset"
}

@(private)
owner_files :: proc(dots: bool) -> ([]string, int) {
	files := make([dynamic]string)
	outside := Outside{dots = dots}
	code := 0
	if has_git_directory() {code = git_files(&files, &outside)}
	else {code = walk_project("", &files, &outside)}
	if code != 0 {return nil, code}
	slice.sort(files[:])
	return files[:], 0 // safety: this view is owned by the command arena and is never freed as a slice.
}

@(private = "file")
shared_packages :: proc(config: formal.Tests_Config) -> ([]formal.Test_Package, string) {
	files, code := owner_files(false)
	if code != 0 {return nil, "cannot enumerate the project files"}
	sources := make([dynamic]formal.Source)
	previous := ""
	for path in files {
		if previous == path || !strings.has_suffix(path, ".odin") {continue}
		previous = path
		in_root := false
		for root in config.roots {if root == "." || formal.under(path, root) {in_root = true; break}}
		if !in_root {continue}
		text, err := os.read_entire_file(path, context.allocator)
		if err != nil {return nil, fmt.aprintf("cannot read %s: %v", path, err)}
		if _, append_err := append(&sources, formal.Source{path = path, text = string(text), kind = .Odin}); append_err != nil {out_of_memory()}
	}
	packages, findings, alloc_err := formal.test_packages(sources[:], config, context.allocator)
	if alloc_err != nil {out_of_memory()}
	if len(findings) > 0 {
		problems := make([dynamic]string)
		for finding in findings {
			if _, err := append(&problems, fmt.aprintf("%s: %s", finding.path, finding.reason)); err != nil {out_of_memory()}
		}
		return nil, strings.join(problems[:], "\n")
	}
	return packages, ""
}

@(private = "file")
shared_operand :: proc(out: Output, source: string) -> (dir, problem: string) {
	hash := reuse.hex_digest(reuse.content_digest(source))
	parent := join_path(out.dir, "shared-tests")
	dir = fmt.aprintf("%s/%s", parent, string(hash[:16]))
	if err := os.make_directory_all(dir); err != nil && !os.is_directory(dir) {return "", fmt.aprintf("cannot create %s: %v", dir, err)}
	path := join_path(dir, "all.odin")
	if existing, err := os.read_entire_file(path, context.allocator); err == nil {
		if string(existing) == source {return dir, ""}
		return "", fmt.aprintf("generated test source at %s has different content", path)
	} else if err != .Not_Exist {return "", fmt.aprintf("cannot read %s: %v", path, err)}
	stage, stage_err := os.make_directory_temp(parent, "write.", context.allocator)
	if stage_err != nil {return "", fmt.aprintf("cannot stage shared test source: %v", stage_err)}
	defer os.remove_all(stage)
	staged := join_path(stage, "all.odin")
	if err := os.write_entire_file(staged, source); err != nil {return "", fmt.aprintf("cannot write %s: %v", staged, err)}
	if fault := rename_exclusive(staged, path); fault.kind != "" {
		if existing, read_err := os.read_entire_file(path, context.allocator); read_err == nil && string(existing) == source {
			return dir, ""
		}
		return "", fmt.aprintf("cannot publish %s: %s", path, fault.message)
	}
	return dir, ""
}

@(private = "file")
shared_options :: proc(out: Output, cwd: string, config: formal.Tests_Config, packages: []formal.Test_Package, program: formal.Test_Program) -> (opts: Odin_Build, problem: string) {
	source, source_err := formal.test_program_source(program, packages, config, context.allocator)
	if source_err != nil {out_of_memory()}
	dir, issue := shared_operand(out, source)
	if issue != "" {return {}, issue}
	flags := make([dynamic]string, 0, len(program.flags)+2)
	if _, err := append(&flags, ..program.flags); err != nil {out_of_memory()}
	if _, err := append(&flags, "-all-packages", fmt.aprintf("-collection:raven_tests=%s", cwd)); err != nil {out_of_memory()}
	return Odin_Build{test = true, complete = true, operand = dir, flags = flags}, ""
}

@(private = "file")
shared_capture :: proc(opts: Odin_Build, inputs: ^Odin_Inputs) -> (now: rule.Inputs, why: string) {
	cache, ok, runner, capture := odin_build_capture(&inputs.state, opts, inputs.odin, inputs.env, inputs.variables, inputs.previous)
	defer reuse.capture_destroy(&capture)
	inputs.previous = cache
	if runner == "" {return {}, "this Odin's test runner cannot take -complete"}
	if !ok {return {}, "cannot capture shared program inputs"}
	now = reuse.capture_end(&capture)
	return now, capture.reason
}

// lifetime: inputs is owned by the request and receives the shared capture cache for fallback.
shared_program_open :: proc(s: reuse.Program_Store, out: Output, cwd: string, request: Odin_Build, config: formal.Tests_Config, setting: Shared_Test_Setting, inputs: ^Odin_Inputs) -> (reuse.Program, []string, int) {
	if !path_is_relative_to(request.operand, cwd) {return {}, nil, 0}
	matches := false
	for program in config.programs {
		if formal.test_program_takes(program, request.flags[:]) {matches = true; break}
	}
	if !matches {return {}, nil, 0}
	packages, problem := shared_packages(config)
	if problem != "" {
		if request.verbose {fmt.eprintfln("raven: shared tests: %s", problem)}
		return {}, nil, 0
	}
	item: formal.Test_Package
	for candidate in packages {
		if request.operand == absolute_normal(candidate.path, cwd) {item = candidate; break}
	}
	if item.name == "" || formal.test_package_apart(config, item.path) != "" {return {}, nil, 0}
	eligible, selected := formal.test_selection(item.name, request.arguments)
	if !eligible {return {}, nil, 0}
	qualified := false
	for program in config.programs {
		if !formal.test_program_takes(program, request.flags[:]) || !formal.test_program_holds(program, item) {continue}
		qualified = true
		opts, issue := shared_options(out, cwd, config, packages, program)
		if issue != "" {
			if request.verbose {fmt.eprintfln("raven: shared tests: %s", issue)}
			continue
		}
		now, why := shared_capture(opts, inputs)
		if !now.known {
			if request.verbose {fmt.eprintfln("raven: shared tests: %s", why)}
			continue
		}
		name := odin_program_name(opts)
		p, found := reuse.program_open(s, false, now, name, context.allocator)
		if !found {
			lock, status := reuse.key_lock(s, now.key, false, context.allocator)
			if status == .Busy {
				if request.verbose {fmt.eprintln("raven: waiting for shared test compilation")}
				lock, status = reuse.key_lock(s, now.key, true, context.allocator)
				if status == .Locked {
					updated, _ := shared_capture(opts, inputs)
					if updated.known && rule.same_digest(now.key, updated.key) {
						p, found = reuse.program_open(s, false, updated, name, context.allocator)
					}
				}
			}
			if status == .Locked {reuse.file_unlock(&lock)}
		}
		if found {
			if request.verbose {fmt.eprintfln("raven: reused shared %s", p.path)}
			arguments := request.arguments
			if !selected {
				args := make([]string, len(arguments)+1)
				copy(args, arguments)
				args[len(arguments)] = fmt.aprintf("-tests:%s.*", item.name)
				arguments = args
			}
			return p, arguments, 0
		}
	}
	if qualified && setting == .Require {return {}, nil, fail(1, "no current shared test program for %s; run: raven builds tests", item.path)}
	return {}, nil, 0
}

@(private = "file")
shared_selected :: proc(names: []string, program: formal.Test_Program) -> bool {
	return len(names) == 0 || slice.contains(names, program.name)
}

// Runs every test of each selected program in one process. Packages that no selected
// program holds are named, because their tests do not run here.
@(private = "file")
run_shared_tests :: proc(s: reuse.Program_Store, out: Output, cwd, compiler: string, config: formal.Tests_Config, packages: []formal.Test_Package, names, arguments: []string) -> int {
	for item in packages {
		reason := formal.test_package_apart(config, item.path)
		if reason == "" {
			held := false
			for program in config.programs {
				if shared_selected(names, program) && formal.test_program_holds(program, item) {held = true; break}
			}
			if held {continue}
			reason = "no selected program includes this package"
		}
		fmt.eprintfln("raven: not run: %s: %s", item.path, reason)
	}
	result := 0
	for program in config.programs {
		if !shared_selected(names, program) {continue}
		// A program also compiles the tests of packages that its members import. Name the
		// members, so that a package kept apart does not run here after all.
		selection := strings.builder_make()
		strings.write_string(&selection, "-tests:")
		count := 0
		for item in packages {
			if !formal.test_program_holds(program, item) || formal.test_package_apart(config, item.path) != "" {continue}
			if count > 0 {strings.write_string(&selection, ",")}
			strings.write_string(&selection, item.name)
			strings.write_string(&selection, ".*")
			count += 1
		}
		run_arguments := make([dynamic]string, 0, len(arguments)+1)
		if _, err := append(&run_arguments, strings.to_string(selection)); err != nil {out_of_memory()}
		if _, err := append(&run_arguments, ..arguments); err != nil {out_of_memory()}
		code := 0
		if count == 0 {
			code = fail(1, "shared %s has no test packages", program.name)
		} else {
			code = run_shared_program(s, out, cwd, compiler, config, packages, program, run_arguments[:])
		}
		fmt.eprintfln("raven: shared %s: %d packages, %s", program.name, count, "passed" if code == 0 else fmt.tprintf("failed (exit %d)", code))
		if result == 0 {result = code}
	}
	return result
}

@(private = "file")
run_shared_program :: proc(s: reuse.Program_Store, out: Output, cwd, compiler: string, config: formal.Tests_Config, packages: []formal.Test_Package, program: formal.Test_Program, arguments: []string) -> int {
	opts, problem := shared_options(out, cwd, config, packages, program)
	if problem != "" {return fail(1, "shared %s: %s", program.name, problem)}
	if code := odin_build_slots(&opts); code != 0 {return code}
	inputs := prepare_odin_inputs(opts, cwd)
	binary, _, code := acquire_odin_program(s, opts, odin_program_name(opts), compiler, &inputs)
	if code != 0 {return code}
	defer reuse.program_close(&binary)
	return supervise(binary.path, arguments, binary)
}

cmd_builds_tests :: proc(args: []string) -> int {
	when ODIN_OS == .Windows {return fail(1, "raven builds tests needs POSIX")}
	if len(args) == 1 && (args[0] == "--help" || args[0] == "help") {fmt.println(BUILDS_TESTS_USAGE); return 0}
	list, run := false, false
	names := make([dynamic]string)
	arguments: []string
	for arg, i in args {
		if arg == "--list" {list = true; continue}
		if arg == "--run" {run = true; continue}
		if arg == "--" {arguments = args[i+1:]; break}
		if strings.has_prefix(arg, "-") {return fail(2, "%s", BUILDS_TESTS_USAGE)}
		if _, err := append(&names, arg); err != nil {out_of_memory()}
	}
	if list && run || len(arguments) > 0 && !run {return fail(2, "%s", BUILDS_TESTS_USAGE)}
	for arg in arguments {
		if !strings.has_prefix(arg, "-threads:") && !strings.has_prefix(arg, "-seed:") {
			return fail(2, "--run takes only -threads:N and -seed:N after --; select tests with raven builds odin test")
		}
	}
	setting, issue := shared_test_setting()
	if issue != "" {return fail(2, "%s", issue)}
	config, problem := read_tests_config()
	if problem != "" {return fail(2, "%s", problem)}
	if !config.set {return fail(2, "%s needs a tests object in %s", BUILDS_TESTS_USAGE, CONFIG_FILE)}
	for name in names {
		known := false
		for program in config.programs {if program.name == name {known = true; break}}
		if !known {return fail(2, "unknown shared test program %s", name)}
	}
	packages, inventory_problem := shared_packages(config)
	if inventory_problem != "" {return fail(2, "%s", inventory_problem)}
	if list {
		for item in packages {
			if reason := formal.test_package_apart(config, item.path); reason != "" {
				fmt.printfln("%s: apart: %s", item.path, reason)
				continue
			}
			members := make([dynamic]string)
			for program in config.programs {
				if (len(names) == 0 || slice.contains(names[:], program.name)) && formal.test_program_holds(program, item) {
					if _, err := append(&members, program.name); err != nil {out_of_memory()}
				}
			}
			fmt.printfln("%s: %s", item.path, strings.join(members[:], ", ") if len(members) > 0 else "no selected program includes this package")
		}
		return 0
	}
	if setting == .Off {
		if run {return fail(2, "--run needs shared test programs, but RAVEN_SHARED_TESTS is off")}
		return 0
	}
	s, out, cwd, compiler, code := odin_build_context()
	if code != 0 {return code}
	if run {return run_shared_tests(s, out, cwd, compiler, config, packages, names[:], arguments)}
	for program in config.programs {
		if len(names) > 0 && !slice.contains(names[:], program.name) {continue}
		opts, option_problem := shared_options(out, cwd, config, packages, program)
		if option_problem != "" {
			fmt.eprintfln("raven: shared %s: %s", program.name, option_problem)
			if setting == .Require {return 1}
			continue
		}
		if slot_code := odin_build_slots(&opts); slot_code != 0 {return slot_code}
		inputs := prepare_odin_inputs(opts, cwd)
		binary, shareable, build_code := acquire_odin_program(s, opts, odin_program_name(opts), compiler, &inputs)
		if build_code != 0 {return build_code}
		reuse.program_close(&binary)
		if !shareable {
			fmt.eprintfln("raven: shared %s could not be kept for reuse", program.name)
			if setting == .Require {return 1}
		} else {fmt.printfln("shared %s: ready", program.name)}
	}
	return 0
}
