package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "../formal"

EXIT_NO_VERDICT :: 3
REFUTE_THREADS :: "4"

report_quint_error :: proc(command: string, code: int, text, reason: string, source_mirror := "") -> int {
	details := formal.quint_message(text)
	// The decoded paths can contain characters that JSON escapes.
	if source_mirror != "" {
		for &line in details.errors {line, _ = strings.replace_all(line, source_mirror, "")}
		details.message, _ = strings.replace_all(details.message, source_mirror, "")
	}
	for line in details.errors {fmt.eprintln(line)}
	if details.message != "" {
		if reason == "" || reason == "Quint did not report a verdict" || reason == "Quint reported errors" {
			return fail(EXIT_NO_VERDICT, "no verdict: %s", details.message)
		}
		fmt.eprintln(details.message)
	}
	if reason == "" || text == "" {
		return fail(EXIT_NO_VERDICT, "no verdict: quint %s ended with exit %d and no message", command, code)
	}
	return fail(EXIT_NO_VERDICT, "no verdict: %s (quint %s exit %d)", reason, command, code)
}

// lifetime: argv belongs to the caller and its strings borrow request.
check_selectors :: proc(argv: ^[dynamic]string, request: formal.Request) -> bool {
	for pair in ([3][2]string{{"--main", request.main}, {"--init", request.init}, {"--step", request.step}}) {
		if pair[1] != "" {
			if _, err := append(argv, pair[0], pair[1]); err != nil {return false}
		}
	}
	return true
}

veil_run_directory :: proc() -> (dir: string, lease: Veil_Lock, ok: bool) {
	out, setup_code := use_output()
	if setup_code != 0 {
		fail(EXIT_NO_VERDICT, "no verdict: cannot prepare the Raven output directory")
		return "", -1, false
	}
	base := out.dir
	when ODIN_OS != .Windows {reap_veil_runs(base)}
	path, err := os.make_directory_temp(base, "veil.", context.allocator)
	if err != nil {
		fail(EXIT_NO_VERDICT, "no verdict: cannot create a Veil run directory in %s: %v", shown_path(out, base), err)
		return "", -1, false
	}
	when ODIN_OS != .Windows {
		var_lock, locked := veil_lock(join_path(path, ".run.lock"), true, true, false)
		if !locked {
			os.remove_all(path)
			fail(EXIT_NO_VERDICT, "no verdict: cannot lock Veil run directory %s", path)
			return "", -1, false
		}
		lease = var_lock
	}
	return absolute(path), lease, true
}

reap_veil_runs :: proc(base: string) {
	now := time.now()
	for info in veil_entries(base) {
		if info.type != .Directory || !strings.has_prefix(info.name, "veil.") ||
		   time.diff(info.modification_time, now) < time.Hour {continue}
		suffix := info.name[len("veil."):]
		if len(suffix) != 10 {continue}
		digits := true
		for c in transmute([]byte)suffix {digits = digits && c >= '0' && c <= '9'}
		if !digits {continue}
		path := join_path(base, info.name)
		lock_path := join_path(path, ".run.lock")
		lock, locked := veil_lock(lock_path, true, false, false)
		if !locked && path_lexists(lock_path) {continue}
		os.remove_all(path)
		if locked {veil_unlock(lock)}
	}
}

release_veil_run :: proc(dir: string, lease: Veil_Lock) {
	os.remove_all(dir)
	when ODIN_OS != .Windows {veil_unlock(lease)}
}

quint_compile_args :: proc(quint: string, request: formal.Request, source: Veil_Source, out: string) -> []string {
	argv, alloc_err := make([dynamic]string)
	names, join_err := strings.join(request.invariants, ",")
	if alloc_err != nil || join_err != nil {return nil}
	_, append_err := append(&argv, quint, "compile", source.spec, "--target", "json", "--invariant", names, "--out", out)
	if append_err != nil || !check_selectors(&argv, request) {return nil}
	// safety: argv lives in the command arena and is never deleted separately.
	return argv[:]
}

quint_typecheck_args :: proc(quint, spec, out: string) -> []string {
	return arguments(quint, "typecheck", spec, "--out", out)
}

quint_result_line :: proc(verdict: formal.Verdict, names: []string, engine, seed: string) -> int {
	if verdict.status == .Violated {
		suffix := fmt.aprintf(", seed %s", seed) if seed != "" else ""
		return write_stdout(fmt.aprintf("%sviolated %s: %s, %s%s\n", formal.verdict_trace(verdict),
			verdict.invariant, engine, plural(verdict.states, "state"), suffix))
	}
	return write_stdout(fmt.aprintf("holds %s: %s, %s\n",
		strings.join(names, ", "), engine, plural(verdict.states, "state")))
}

veil_automatic :: proc(choice: formal.Choice, settings: Veil_Settings, quint, dir: string,
	source: Veil_Source, env: []string, quiet: ^os.File, refute: bool) -> int {
	request := choice.request
	compiled := join_path(dir, "compiled.json")
	compile_args := quint_compile_args(quint, request, source, compiled)
	if len(compile_args) == 0 {return fail(EXIT_NO_VERDICT, "no verdict: cannot allocate Quint compile command")}
	code := run_prepared(compile_args, env, "", quiet)
	text, _ := read_text(compiled)
	if code != 0 || text == "" {return report_quint_error("compile", code, text, "", source.mirror)}
	typechecked := join_path(dir, "typechecked.json")
	code = run_prepared(quint_typecheck_args(quint, source.spec, typechecked), env, "", quiet)
	modules, _ := read_text(typechecked)
	if code != 0 || modules == "" {return report_quint_error("typecheck", code, modules, "", source.mirror)}
	opaque_guards: []string
	set_fold: bool
	model, uses, problem := formal.wrapper(text, request, source.import_path, &opaque_guards, &set_fold, modules)
	if problem != "" {
		return fail(EXIT_NO_VERDICT, "no verdict: %s is not known to Raven; rewrite it, or name an engine with --backend", problem)
	}
	wrapper_file := source.wrapper
	if err := os.write_entire_file(wrapper_file, model); err != nil {
		return fail(EXIT_NO_VERDICT, "no verdict: cannot write Veil wrapper: %v", err)
	}
	line := choice.line
	if len(uses) > 0 {
		line = fmt.aprintf("%s, and that %s have a value", line, strings.join(uses, ", "))
	}
	if set_fold {line = strings.concatenate({line, "; set fold uses Veil's iteration order"})}
	fmt.eprintln(line)

	names := make([]string, len(request.invariants)+1)
	for _, i in request.invariants {names[i] = fmt.aprintf("raven_inv%d", i+1)}
	names[len(request.invariants)] = "raven_defined"
	out := join_path(dir, "veil.json")
	argv := make([dynamic]string)
	append(&argv, quint, "verify", wrapper_file, "--backend", "veil", "--main", "raven_check",
		"--init", "raven_init", "--step", "raven_step", "--out", out, "--invariants")
	append(&argv, ..names)
	code = run_veil(argv[:], settings, env, quiet)
	text, _ = read_text(out)
	verdict := formal.quint_verdict(code, text, names, definedness = true)
	switch verdict.status {
	case .No_Verdict:
		report_quint_error("verify", code, text, verdict.reason, source.mirror)
		if strings.contains(text, "external command 'git'") {
			fmt.eprintln("raven: Veil could not run git; set RAVEN_TOOL_GIT to a working executable, run raven veil clean --all, then raven veil install")
			return EXIT_NO_VERDICT
		}
		if strings.contains(text, "Veil could not build a model checker for the spec") {
			limit := ""
			switch {
			case strings.contains(text, "maximum recursion depth has been reached"):
				limit = "Lean's recursion limit while elaborating the Veil module; break up deeply nested expressions or split large actions or invariants"
			case strings.contains(text, "maximum recursion depth reached in the code generator"):
				limit = "Lean's code generator recursion limit; split large actions or invariants"
			case strings.contains(text, "maximum number of heartbeats"):
				limit = "Lean's elaboration work limit; simplify large expressions, actions or invariants"
			case strings.contains(text, "stack overflow") || strings.contains(text, "deep recursion was detected"):
				limit = "Lean's stack limit; break up deeply nested expressions or split large actions or invariants"
			}
			if limit != "" {fmt.eprintfln("raven: checker build hit %s", limit)}
		}
		fmt.eprintln("raven: --backend tlc also visits every reachable state (needs Java)")
		if strings.contains(text, "read each other through a definition") {
			fmt.eprintln("raven: bind the old values with val before the all block, then assign from those bindings")
		}
		return EXIT_NO_VERDICT
	case .Undefined:
		fmt.eprint(formal.verdict_trace(verdict))
		if len(opaque_guards) > 0 {
			return fail(EXIT_NO_VERDICT, "no verdict: could not establish definedness (%s); move guards from %s into the enclosing all, or run raven quint simulate",
				strings.join(uses, ", "), strings.join(opaque_guards, ", "))
		}
		return fail(EXIT_NO_VERDICT, "no verdict: undefined value (%s); run raven quint simulate to locate the use",
			strings.join(uses, ", "))
	case .Violated:
		i := 0
		for names[i] != verdict.invariant {i += 1}
		verdict.invariant = request.invariants[i]
		if output_code := quint_result_line(verdict, request.invariants, "veil", ""); output_code != 0 {return EXIT_NO_VERDICT}
		return 0 if refute else EXIT_FAILURE
	case .Holds:
		if output_code := quint_result_line(verdict, request.invariants, "veil", ""); output_code != 0 {return EXIT_NO_VERDICT}
		return EXIT_FAILURE if refute else 0
	}
	return EXIT_NO_VERDICT
}

quint_veil :: proc(args: []string, choice: formal.Choice, settings: Veil_Settings, dir: string, refute: bool,
	source: Veil_Source = {}, resolved_quint: string = "") -> int {
	when ODIN_OS == .Windows {return fail(EXIT_NO_VERDICT, "no verdict: Veil requires Darwin or Linux")}
	quint := resolved_quint
	if quint == "" {
		resolved, resolve_code := veil_quint(EXIT_NO_VERDICT)
		if resolve_code != 0 {return resolve_code}
		quint = resolved
	}
	lock, locked := veil_lock(settings.lock, false, false, true)
	if !locked {
		if !path_lexists(settings.lock) {return fail(EXIT_NO_VERDICT, "no verdict: %s", VEIL_INSTALL_HINT)}
		return fail(EXIT_NO_VERDICT, "no verdict: cannot lock %s", settings.lock)
	}
	defer {
		veil_unlock(lock)
		veil_limit(settings)
	}
	if dir == "" {
		tmp, lease, made := veil_run_directory()
		if !made {return EXIT_NO_VERDICT}
		defer release_veil_run(tmp, lease)
		return quint_veil_locked(args, choice, tmp, refute, settings, quint, source)
	}
	return quint_veil_locked(args, choice, dir, refute, settings, quint, source)
}

quint_veil_locked :: proc(args: []string, choice: formal.Choice, dir: string, refute: bool, settings: Veil_Settings, quint: string,
	snapshot: Veil_Source) -> int {
	quiet, err := os.open("/dev/null", os.O_WRONLY)
	if err != nil {return fail(EXIT_NO_VERDICT, "no verdict: cannot open /dev/null: %v", err)}
	defer os.close(quiet)
	env := veil_runtime_env(settings, dir)
	if issue := veil_ready_problem(settings, quint, env, quiet); issue != "" {
		return fail(EXIT_NO_VERDICT, "no verdict: %s", issue)
	}
	if choice.path == .As_Given {
		fmt.eprintln(choice.line)
		argv := make([dynamic]string)
		append(&argv, quint, "verify")
		append(&argv, ..args)
		return run_veil(argv[:], settings, env, nil)
	}
	source := snapshot
	if source.spec == "" {
		copied, problem := veil_snapshot(dir, choice.request.spec)
		if problem != "" {return fail(EXIT_NO_VERDICT, "no verdict: %s", problem)}
		source = copied
	}
	return veil_automatic(choice, settings, quint, dir, source, env, quiet, refute)
}

cmd_quint_verify :: proc(args: []string) -> int {
	choice, problem := formal.choose(args)
	information := formal.information_args(args)
	use_veil := problem == "" && !information && choice.engine == .Veil
	settings: Veil_Settings
	when ODIN_OS != .Windows {
		if use_veil {
			validated, code := veil_settings()
			if code != 0 {return code}
			settings = validated
		}
	}
	extra := make([dynamic]string)
	if !information {
		out, code := use_output()
		if code != 0 {return fail(EXIT_NO_VERDICT, "no verdict: cannot prepare the Raven output directory")}
		append(&extra, strings.concatenate({"OUT_DIR=", out.apalache}))
		if os.get_env_alloc("TMPDIR", context.allocator) == "" {
			temp, err := os.temp_directory(context.allocator)
			if err != nil {return fail(EXIT_NO_VERDICT, "no verdict: cannot locate system temporary directory: %v", err)}
			append(&extra, strings.concatenate({"TMPDIR=", temp if temp != "" else "/tmp"}))
		}
	}
	if problem != "" {return fail(EXIT_USAGE, "%s", problem)}
	if use_veil {return quint_veil(args, choice, settings, "", false)}
	argv, ok := quint_verify_args(args, checker_endpoint)
	if !ok {return fail(EXIT_NO_VERDICT, "no verdict: cannot allocate a local Quint verification endpoint")}
	if choice.line != "" {fmt.eprintln(choice.line)}
	return run(argv[:], extra_env = extra[:])
}

refute_one :: proc(request: formal.Request) -> int {
	settings: Veil_Settings
	when ODIN_OS != .Windows {
		validated, setting_code := veil_settings()
		if setting_code != 0 {return setting_code}
		settings = validated
	}
	if _, setup_code := use_output(); setup_code != 0 {
		return fail(EXIT_NO_VERDICT, "no verdict: cannot prepare the Raven output directory")
	}
	quint, resolve_code := veil_quint(EXIT_NO_VERDICT)
	if resolve_code != 0 {return resolve_code}
	dir, lease, made := veil_run_directory()
	if !made {return EXIT_NO_VERDICT}
	defer release_veil_run(dir, lease)
	source, source_problem := veil_snapshot(dir, request.spec)
	if source_problem != "" {return fail(EXIT_NO_VERDICT, "no verdict: %s", source_problem)}
	quiet, err := os.open("NUL" when ODIN_OS == .Windows else "/dev/null", os.O_WRONLY)
	if err != nil {return fail(EXIT_NO_VERDICT, "no verdict: cannot suppress Quint output: %v", err)}
	defer os.close(quiet)
	out := join_path(dir, "simulation.json")
	simulation := request.simulation
	argv := make([dynamic]string)
	append(&argv, quint, "run", source.spec, "--backend", "rust", "--invariant", request.invariants[0],
		"--max-samples", simulation.samples, "--max-steps", simulation.steps, "--seed", simulation.seed, "--n-threads", REFUTE_THREADS,
		"--out", out)
	if !check_selectors(&argv, request) {return fail(EXIT_NO_VERDICT, "no verdict: cannot allocate Quint run selectors")}
	fmt.eprintfln("raven: engine simulator (refute): seed %s, %s samples, %s steps, %s threads",
		simulation.seed, simulation.samples, simulation.steps, REFUTE_THREADS)
	code := refute_run(argv[:], settings, dir, quiet)
	text, _ := read_text(out)
	verdict := formal.quint_verdict(code, text, request.invariants, simulator = true)
	if verdict.status == .Violated {
		if !formal.simulated_definition(text, request.main, request.invariants[0]) {
			compiled := join_path(dir, "compiled.json")
			compile_args := quint_compile_args(quint, request, source, compiled)
			if len(compile_args) == 0 {return fail(EXIT_NO_VERDICT, "no verdict: cannot allocate Quint compile command")}
			compile_code := refute_run(compile_args, settings, dir, quiet)
			compile_text, _ := read_text(compiled)
			if compile_code != 0 || compile_text == "" {
				return report_quint_error("compile", compile_code, compile_text, "", source.mirror)
			}
			typechecked := join_path(dir, "typechecked.json")
			type_code := refute_run(quint_typecheck_args(quint, source.spec, typechecked), settings, dir, quiet)
			modules, _ := read_text(typechecked)
			if type_code != 0 || modules == "" {
				return report_quint_error("typecheck", type_code, modules, "", source.mirror)
			}
			if !formal.refute_definition(compile_text, request.invariants[0], modules) {
				return fail(EXIT_NO_VERDICT, "no verdict: expected a named definition in %s", request.invariants[0])
			}
		}
		return 0 if quint_result_line(verdict, request.invariants, "simulator", simulation.seed) == 0 else EXIT_NO_VERDICT
	}
	if verdict.status != .Holds {return report_quint_error("run", code, text, verdict.reason, source.mirror)}
	fmt.eprintfln("raven: no violation in %s samples, which proves nothing; checking every reachable state with veil", simulation.samples)
	return quint_veil(nil, {.Automatic, .Veil, "raven: engine veil (refute fallback): checks every reachable state", request},
		settings, dir, true, source, quint)
}

// lifetime: the caller owns the output handles until the child exits.
refute_run :: proc(argv: []string, settings: Veil_Settings, dir: string, quiet: ^os.File, stderr: ^os.File = nil) -> int {
	when ODIN_OS != .Windows {
		if lock, locked := veil_lock(settings.lock, false, false, true); locked {
			defer veil_unlock(lock)
			if veil_real_directory(settings.home) && os.is_file(veil_marker(settings)) {
				return run_prepared(argv, veil_runtime_env(settings, dir), "", quiet, stderr)
			}
		}
	}
	return run_prepared(argv, nil, "", quiet, stderr)
}
