package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "../formal"
import "../reuse"
import rule "../reuse/rule"

BUILDS_ODIN_USAGE :: `raven builds odin build|test PACKAGE [compiler arguments] [-- program arguments]

--fresh      compile even when a matching program exists
--slots N    share a per-user limit on active compilations
--verbose    report waiting for compilation and whether the program was compiled or reused
build        print the program path, or copy to -out:FILE and print FILE
test         run the test program with its arguments and environment
             use -- -tests:A,B -threads:N -seed:N to select tests and set runtime options`

Odin_Build :: struct {
	test, fresh, verbose, file, complete: bool,
	operand, out: string,
	flags: [dynamic]string,
	arguments: []string,
	slots: int,
}

odin_positive :: proc(text: string) -> (int, bool) {
	if !is_positive_int(text) {return 0, false}
	return strconv.parse_int(text, 10)
}

odin_build_args :: proc(args: []string) -> (Odin_Build, string) {
	opts: Odin_Build
	opts.flags.allocator = context.allocator
	kind_seen := false
	for i := 0; i < len(args); i += 1 {
		arg := args[i]
		switch arg {
		case "--":
			if opts.operand == "" {return opts, "expected raven builds odin build|test PACKAGE"}
			if !opts.test {return opts, "only test takes arguments after --"}
			opts.arguments = args[i+1:]
			return opts, ""
		case "--fresh":
			opts.fresh = true
		case "--verbose":
			opts.verbose = true
		case "--slots":
			i += 1
			if i >= len(args) {return opts, "write --slots N with a positive integer"}
			slots, ok := odin_positive(args[i])
			if !ok {return opts, "write --slots N with a positive integer"}
			opts.slots = slots
		case:
			if !kind_seen {
				if arg != "build" && arg != "test" {return opts, "expected raven builds odin build|test PACKAGE"}
				opts.test = arg == "test"
				kind_seen = true
				continue
			}
			if opts.operand == "" {
				if arg == "" || strings.has_prefix(arg, "-") {return opts, "expected raven builds odin build|test PACKAGE"}
				opts.operand = arg
				continue
			}
			flag, _, value := strings.partition(arg, ":")
			switch flag {
			case "-out":
				if opts.test {return opts, "use -out:FILE with build"}
				if value == "" || opts.out != "" {return opts, "write one -out:FILE"}
				opts.out = value
				continue
			case "-build-mode", "-overlay", "-print-linker-flags", "-keep-temp-files", "-keep-executable":
				return opts, fmt.aprintf("%s is managed by Raven; use odin directly to set it", flag)
			case "-file":
				opts.file = true
			case "-define":
				name, _, _ := strings.partition(value, "=")
				if opts.test {
					switch name {
					case "ODIN_TEST_NAMES": return opts, "write -- -tests:A,B"
					case "ODIN_TEST_THREADS": return opts, "write -- -threads:N"
					case "ODIN_TEST_RANDOM_SEED": return opts, "write -- -seed:N"
					}
				}
			}
			if strings.has_prefix(flag, "-export-") || strings.has_prefix(flag, "-show-") {
				return opts, fmt.aprintf("%s is managed by Raven; use odin directly to set it", flag)
			}
			if _, err := append(&opts.flags, arg); err != nil {out_of_memory()}
		}
	}
	if opts.operand == "" {return opts, "expected raven builds odin build|test PACKAGE"}
	return opts, ""
}

odin_program_name :: proc(opts: Odin_Build) -> string {
	name := path_name(opts.operand)
	if opts.file {name = strings.trim_suffix(name, ".odin")}
	if name == "" || name == "printed" || name[0] == '.' || name[0] == '-' {return "program"}
	out, err := make([]byte, len(name))
	if err != nil {out_of_memory()}
	for b, i in transmute([]byte)name {
		out[i] = b if (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') ||
		              (b >= '0' && b <= '9') || b == '.' || b == '_' || b == '-' else '_'
	}
	return string(out)
}

odin_runner_arguments :: proc(args: []string) -> bool {
	for arg in args {
		if strings.has_prefix(arg, "-tests:") || strings.has_prefix(arg, "-threads:") ||
		   strings.has_prefix(arg, "-seed:") {return true}
	}
	return false
}

odin_compile :: proc(compiler: string, opts: Odin_Build, w: reuse.Work, runner, runner_path: string, env: []string, slots: int) -> int {
	argv, err := make([dynamic]string, 0, len(opts.flags)+8)
	if err != nil {out_of_memory()}
	defer delete(argv)
	append(&argv, compiler, "build", opts.operand)
	append(&argv, ..opts.flags[:])
	append(&argv, fmt.aprintf("-out:%s", w.program), "-export-dependencies:json",
		fmt.aprintf("-export-dependencies-file:%s/deps.json", w.dir))
	if opts.test {append(&argv, "-build-mode:test")}
	if runner != "" {
		path := join_path(w.dir, "runner.odin")
		overlay := join_path(w.dir, "overlay.json")
		mapping := struct {Replace: map[string]string}{}
		if _, map_err := map_insert(&mapping.Replace, runner_path, path); map_err != nil {out_of_memory()}
		data, marshal_err := json.marshal(mapping)
		if marshal_err != nil || os.write_entire_file(path, runner) != nil || os.write_entire_file(overlay, data) != nil {
			return fail(1, "cannot write Odin runner overlay in %s", w.dir)
		}
		append(&argv, fmt.aprintf("-overlay:%s", overlay))
	}
	slot, slot_ok := odin_compile_slot(slots)
	if !slot_ok {return 1}
	defer reuse.file_unlock(&slot)
	process, start_err := os.process_start({command = argv[:], env = env, stdin = os.stdin, stdout = os.stderr, stderr = os.stderr})
	if start_err != nil {return fail(1, "cannot start %s: %v", compiler, start_err)}
	code, waited := wait_exit_code(process)
	if !waited {return fail(1, "waiting for %s failed", compiler)}
	return code
}

// lifetime: fault belongs to the caller through diagnostic formatting.
odin_program_fault :: proc(prefix: string, fault: ^reuse.Program_Fault) {
	fmt.eprintfln("raven: %s: cannot %s %s: %s (errno %d)", prefix, fault.operation,
	              reuse.fault_path(fault), os.error_string(os.Platform_Error(fault.errno)), fault.errno)
}

// lifetime: fault belongs to the caller through diagnostic formatting.
odin_program_error :: proc(s: reuse.Program_Store, err: reuse.Program_Error, fault: ^reuse.Program_Fault) -> int {
	if fault.operation != "" && fault.errno != 0 {
		odin_program_fault(fmt.tprintf("program store %s", s.dir), fault)
		return 1
	}
	return fail(1, "program store %s: %v", s.dir, err)
}

Odin_Inputs :: struct {
	state: Verify_Reuse,
	odin, clang: Reuse_Tool_Info,
	env: []string,
	variables: Odin_Link_Environment,
	previous: ^reuse.Cache, // lifetime: owned by the command arena through all captures
}

prepare_odin_inputs :: proc(opts: Odin_Build, cwd: string) -> Odin_Inputs {
	allocator := context.allocator
	state := Verify_Reuse{allocator = allocator, system = verify_system(), root = cwd}
	state.apple.off = apple_names_target(opts.flags[:])
	state.raven_source = raven_source_identity()
	odin := reuse_tool_info(&state, .Odin)
	clang := reuse_tool_info(&state, .Clang)
	env := odin_program_environment(&state.apple, clang, allocator)
	variables := Odin_Link_Environment{library_path = os.get_env_alloc("LIBRARY_PATH", allocator)}
	when ODIN_OS == .Linux {
		variables.search, variables.search_ok = reuse_query(clang.path, "-print-search-dirs")
	}
	return {state, odin, clang, env, variables, nil}
}

// lifetime: inputs belongs to the command; its capture cache lives in the command arena.
acquire_odin_program :: proc(s: reuse.Program_Store, opts: Odin_Build, name, compiler: string, inputs: ^Odin_Inputs) -> (reuse.Program, bool, int) {
	allocator := context.allocator
	state := &inputs.state
	odin, clang, env, variables := inputs.odin, inputs.clang, inputs.env, inputs.variables
	key: reuse.File_Lock
	fault: reuse.Program_Fault
	defer reuse.file_unlock(&key)
	cache, known, runner, before := odin_build_capture(state, opts, odin, env, variables, inputs.previous)
	defer reuse.capture_destroy(&before)
	if opts.test && runner == "" && (opts.complete || odin_runner_arguments(opts.arguments)) {
		return {}, false, fail(2, "this Odin's test runner cannot take -tests: or -complete at run time safely")
	}
	now: rule.Inputs
	if known {now = reuse.capture_end(&before)}
	reported_wait := false
	for now.known {
		p, found := reuse.program_open(s, opts.fresh, now, name, allocator)
		if found {
			if opts.verbose {fmt.eprintfln("raven: reused %s", p.path)}
			return p, true, 0
		}
		lock, status := reuse.key_lock(s, now.key, false, allocator, &fault)
		if status == .Busy {
			if opts.verbose && !reported_wait {
				fmt.eprintln("raven: waiting for another compilation")
				reported_wait = true
			}
			lock, status = reuse.key_lock(s, now.key, true, allocator, &fault)
			if status == .Locked {
				next_cache, next_known, next_runner, next := odin_build_capture(state, opts, odin, env, variables, cache)
				reuse.capture_destroy(&before)
				before, cache, known, runner = next, next_cache, next_known, next_runner
				updated: rule.Inputs
				if known {updated = reuse.capture_end(&before)}
				if !updated.known || !rule.same_digest(now.key, updated.key) {
					reuse.file_unlock(&lock)
					now = updated
					continue
				}
				now = updated
			}
		}
		if status != .Locked {return {}, false, odin_program_error(s, .Io, &fault)}
		key = lock
		// A preceding compiler may have published between our first look and this lock.
		p, found = reuse.program_after_key(s, opts.fresh, now, name, allocator)
		if found {
			if opts.verbose {fmt.eprintfln("raven: reused %s", p.path)}
			return p, true, 0
		}
		break
	}
	if opts.test && runner == "" && (opts.complete || odin_runner_arguments(opts.arguments)) {
		return {}, false, fail(2, "this Odin's test runner cannot take -tests: or -complete at run time safely")
	}
	work, work_err := reuse.work_begin(s, name, allocator, &fault)
	if work_err != .None {return {}, false, odin_program_error(s, work_err, &fault)}
	defer reuse.work_discard(&work)
	runner_path := join_path(odin.root, "core/testing/runner.odin")
	if clang.apple && !apple_current(&state.apple) {
		env = odin_build_environment("/usr/bin/clang" if clang.real else clang.path, allocator)
	}
	if code := odin_compile(compiler, opts, work, runner, runner_path, env, opts.slots); code != 0 {return {}, false, code}
	record: rule.Record
	reason := before.reason if before.reason != "" else "out of memory capturing inputs"
	if known && now.known {
		reason = odin_compiler_witness(&before, work.dir, odin.root)
		if reason == "" {
			state.tools[.Odin] = {}
			state.tools[.Clang] = {}
			after_odin := reuse_tool_info(state, .Odin)
			after_clang := reuse_tool_info(state, .Clang)
			after_env := odin_program_environment(&state.apple, after_clang, allocator)
			when ODIN_OS == .Linux {
				variables.search, variables.search_ok = reuse_query(after_clang.path, "-print-search-dirs")
			}
			_, after_known, _, after := odin_build_capture(state, opts, after_odin, after_env, variables, cache)
			unchanged := after_known && rule.may_store(.Passed, now, reuse.capture_end(&after))
			reuse.capture_destroy(&after)
			if unchanged {record = rule.record_of(.Passed, now)} else {reason = "inputs changed during compilation"}
		}
	}
	if reason != "" {fmt.eprintfln("raven: compiled each time: %s", reason)}
	used: u64
	program, err := reuse.program_publish(s, &work, record, name, opts.operand, allocator, &used,
	                                      unshared = true, fault = &fault)
	if err != .None {return {}, false, odin_program_error(s, err, &fault)}
	if fault.operation == "make room" {
		fmt.eprintfln("raven: program store is full of programs in use (%.2f of %d MB); this program is not shared",
		             f64(used)/f64(1<<20), s.limit >> 20)
	} else if fault.operation != "" {
		prefix := "program not shared" if program.private.dir != "" else "program store bookkeeping"
		odin_program_fault(prefix, &fault)
	}
	if opts.verbose {fmt.eprintfln("raven: compiled %s", program.path)}
	return program, record.intact && program.private.dir == "" && fault.operation == "", 0
}

program_store_limit :: proc(default_mb: u64) -> (bytes: u64, soft: bool, code: int) {
	limit := default_mb
	env, explicit_limit := os.lookup_env("RAVEN_PROGRAM_STORE_MB", context.allocator)
	if explicit_limit {
		mb, ok := strconv.parse_u64(env, 10)
		if !ok || !is_positive_int(env) || mb > max(u64)>>20 {
			return 0, false, fail(2, "RAVEN_PROGRAM_STORE_MB must be a positive integer in range")
		}
		limit = mb
	}
	return limit << 20, !explicit_limit, 0
}

cmd_builds_odin :: proc(args: []string) -> int {
	if len(args) == 1 && (args[0] == "--help" || args[0] == "help") {
		fmt.println(BUILDS_ODIN_USAGE)
		return 0
	}
	when ODIN_OS == .Windows {
		return fail(1, "raven builds odin needs POSIX")
	}
	opts, problem := odin_build_args(args)
	defer delete(opts.flags)
	if problem != "" {return fail(2, "%s", problem)}
	setting := Shared_Test_Setting.Off
	config: formal.Tests_Config
	problem = ""
	if opts.test {
		setting, problem = shared_test_setting()
		if problem != "" {return fail(2, "%s", problem)}
		config, problem = read_tests_config()
		if problem != "" && opts.verbose {fmt.eprintfln("raven: shared tests: %s", problem)}
		opts.complete = config.set && !slice.contains(opts.arguments, "-help")
		for arg in opts.arguments {
			if arg == "-complete" || strings.has_prefix(arg, "-complete:") {
				return fail(2, "test completion arguments are managed by Raven")
			}
		}
	}
	slot_code := odin_build_slots(&opts)
	if slot_code != 0 {return slot_code}
	s, out, cwd, compiler, code := odin_build_context()
	if code != 0 {return code}
	opts.operand = absolute_normal(opts.operand, cwd)
	store_root := path_parent(s.dir)
	destination := ""
	if opts.out != "" {
		destination = build_odin_destination(opts.out, store_root)
		if destination == "" {return fail(2, "-out:FILE must name a file outside %s with an existing parent", store_root)}
	}
	inputs := prepare_odin_inputs(opts, cwd)
	if opts.test && setting != .Off && config.set && problem == "" && !opts.fresh && !opts.file {
		shared, arguments, status := shared_program_open(s, out, cwd, opts, config, setting, &inputs)
		if status != 0 {return status}
		if shared.path != "" {
			defer reuse.program_close(&shared)
			return odin_exec_program(shared, arguments, opts.complete)
		}
	}
	program, _, status := acquire_odin_program(s, opts, odin_program_name(opts), compiler, &inputs)
	if status != 0 {return status}
	defer reuse.program_close(&program)
	if opts.test {return odin_exec_program(program, opts.arguments, opts.complete)}
	if destination != "" {
		if !copy_odin_program(program, destination) {return fail(1, "cannot copy program to %s", opts.out)}
		fmt.println(opts.out)
		return 0
	}
	fault: reuse.Program_Fault
	if err := reuse.program_printed(&program, &fault); err != .None {return odin_program_error(s, err, &fault)}
	fmt.println(program.path)
	return 0
}

// lifetime: opts belongs to the caller, which retains the resulting slot limit.
odin_build_slots :: proc(opts: ^Odin_Build) -> int {
	if opts.slots == 0 {
		if env := os.get_env_alloc("RAVEN_COMPILE_SLOTS", context.allocator); env != "" {
			n, ok := odin_positive(env)
			if !ok {return fail(2, "RAVEN_COMPILE_SLOTS must be a positive integer")}
			opts.slots = n
		}
	}
	return 0
}

odin_build_context :: proc() -> (reuse.Program_Store, Output, string, string, int) {
	limit, soft, limit_code := program_store_limit(2048)
	if limit_code != 0 {return {}, {}, "", "", limit_code}
	compiler, found := find_tool("odin")
	if !found {return {}, {}, "", "", fail(127, "cannot find odin on PATH")}
	cwd, cwd_err := os.get_working_directory(context.allocator)
	if cwd_err != nil {return {}, {}, "", "", fail(1, "cannot determine project directory: %v", cwd_err)}
	out, code := use_output()
	if code != 0 {return {}, {}, "", "", code}
	store_root := join_path(out.dir, "program-store")
	s := reuse.Program_Store{dir = join_path(store_root, "v1"), limit = limit, soft = soft}
	return s, out, cwd, compiler, 0
}
