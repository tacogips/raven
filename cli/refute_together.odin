package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "../formal"

@(private)
Witnessed :: struct {name: string, traces: int}

@(private)
common_search_problem :: proc(reason: string) {
	fmt.eprintfln("raven: the common search decided nothing: %s", reason)
}

@(private)
refute_together :: proc(request: formal.Request, settings: Veil_Settings) -> (seen: []Witnessed, samples: int) {
	when ODIN_OS == .Windows {return nil, 0}
	if len(request.invariants) < 2 {return nil, 0}
	dir, lease, made := veil_run_directory()
	if !made {return nil, 0}
	defer release_veil_run(dir, lease)
	source, problem := veil_snapshot(dir, request.spec, collect = true)
	if problem != "" {
		common_search_problem(problem)
		return nil, 0
	}
	main := request.main
	if main == "" {main = strings.trim_suffix(basename(request.spec), ".qnt")}
	names, alloc_err := formal.witness_names(source.texts, source.main_text, main, request.invariants, context.allocator)
	if alloc_err != nil {
		common_search_problem("cannot allocate witness names")
		return nil, 0
	}
	if len(names) < 2 {return nil, 0}
	quint, resolve_code := veil_quint(EXIT_NO_VERDICT)
	if resolve_code != 0 {return nil, 0}
	budget, valid := strconv.parse_u64(request.simulation.samples, 10)
	if !valid || budget == 0 {return nil, 0}
	count := int(min(budget, formal.TOGETHER_SAMPLES))
	path := join_path(dir, "witness.log")
	output, open_err := os.open(path, {.Write, .Create, .Trunc}, os.Permissions_Default_File)
	if open_err != nil {
		common_search_problem("cannot open the witness report")
		return nil, 0
	}
	code := witness_run(request, names, settings, quint, dir, source.spec, count, output)
	close_err := os.close(output)
	if code != 0 || close_err != nil {
		common_search_problem(fmt.aprintf("quint run exited %d or its report could not be closed", code))
		return nil, 0
	}
	text, _ := read_text(path)
	counts, ok := formal.witness_report(text, names, count, context.allocator)
	if !ok {
		common_search_problem("unreadable witness report")
		return nil, 0
	}
	results, err := make([]Witnessed, len(names))
	if err != nil {return nil, 0}
	for name, i in names {results[i] = {name, counts[i]}}
	return results, count
}

// lifetime: the caller owns output through the child wait.
@(private = "file")
witness_run :: proc(request: formal.Request, names: []string, settings: Veil_Settings, quint, dir, spec: string,
	samples: int, output: ^os.File) -> int {
	quiet, err := os.open("NUL" when ODIN_OS == .Windows else "/dev/null", os.O_WRONLY)
	if err != nil {return EXIT_NO_VERDICT}
	simulation := request.simulation
	argv, make_err := make([dynamic]string)
	if make_err != nil {
		os.close(quiet)
		return EXIT_NO_VERDICT
	}
	defer delete(argv)
	_, append_err := append(&argv, quint, "run", spec,
		"--backend", "rust", "--no-invariant", "--max-samples", fmt.aprint(samples), "--max-steps", simulation.steps,
		"--seed", simulation.seed, "--n-threads", REFUTE_THREADS, "--verbosity", "2", "--witnesses")
	if append_err == nil {
		for name in names {
			_, append_err = append(&argv, fmt.aprintf("not(%s)", name))
			if append_err != nil {break}
		}
	}
	code := EXIT_NO_VERDICT
	if append_err == nil && check_selectors(&argv, request) {
		code = refute_run(argv[:], settings, dir, output, quiet)
	}
	close_err := os.close(quiet)
	return code if close_err == nil else EXIT_NO_VERDICT
}

cmd_refute :: proc(args: []string) -> int {
	request, problem := formal.refute_request(args)
	if problem != "" {return fail(EXIT_USAGE, "%s", problem)}
	if len(request.invariants) == 1 && request.witnessed == "" {return refute_one(request)}
	settings: Veil_Settings
	when ODIN_OS != .Windows {
		validated, setting_code := veil_settings()
		if setting_code == 0 {settings = validated}
		else {return 0 if request.witnessed != "" else setting_code}
	}
	witnesses: []Witnessed
	samples: int
	when ODIN_OS != .Windows {
		if settings.root != "" {witnesses, samples = refute_together(request, settings)}
	}
	if request.witnessed != "" {
		lines, err := make([dynamic]string)
		if err != nil {return EXIT_NO_VERDICT}
		defer delete(lines)
		for witness in witnesses {
			if witness.traces > 0 {
				if _, append_err := append(&lines, witness.name, "\n"); append_err != nil {return EXIT_NO_VERDICT}
			}
		}
		text, join_err := strings.concatenate(lines[:], context.allocator)
		if join_err != nil || os.write_entire_file(request.witnessed, text) != nil {return EXIT_NO_VERDICT}
		return 0
	}
	result := 0
	for name in request.invariants {
		code := 0
		reached := 0
		for witness in witnesses {
			if witness.name == name {reached = witness.traces; break}
		}
		if reached > 0 {
			code = write_stdout(fmt.aprintf("violated %s: simulator, reached in %d of %d traces, seed %s\n",
				name, reached, samples, request.simulation.seed))
			if code != 0 {code = EXIT_NO_VERDICT}
		} else {
			one := request
			one.invariants = {name}
			code = refute_one(one)
		}
		if result == 0 {result = code}
	}
	return result
}
