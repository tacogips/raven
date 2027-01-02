package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "../formal"

FORMAL_USAGE :: `raven formal places [--json]
raven formal require [--planned] REQUIREMENT [and REQUIREMENT]...

model PATH [--samples N] [--steps N] [--seed N]... [--invariant I] [--init A] [--step A]
           [--main M] [--runs A,B] [--verify A,B] [--refute A,B] [--witness W=RUN]...
           [--replay PACKAGE [--traces N]]
proof PATH [--theorems N]`

cmd_formal :: proc(args: []string) -> int {
	if len(args) == 1 && (args[0] == "--help" || args[0] == "help") {fmt.println(FORMAL_USAGE); return 0}
	if len(args) == 0 {return fail(2, "%s", FORMAL_USAGE)}
	switch args[0] {
	case "places":
		if len(args) == 1 {return cmd_formal_places(false)}
		if len(args) == 2 && args[1] == "--json" {return cmd_formal_places(true)}
	case "require":
		return cmd_formal_require(args[1:])
	}
	return fail(2, "%s", FORMAL_USAGE)
}

@(private = "file")
formal_place_file :: proc(path: string) -> bool {
	for ext in ([]string{".py", ".sh", ".bash", ".zsh"}) {
		if strings.has_suffix(path, ext) {return true}
	}
	name := basename(path)
	if name == ".mise.toml" || (strings.has_prefix(name, "mise") && strings.has_suffix(name, ".toml")) {return true}
	if !strings.has_prefix(path, ".github/workflows/") {return false}
	return (strings.has_suffix(name, ".yaml") || strings.has_suffix(name, ".yml")) && path == join_path(".github/workflows", name)
}

@(private = "file")
formal_place_reason :: proc(reason: formal.Place_Reason) -> string {
	switch reason {
	case .Tamper: return "tamper"
	case .Coverage: return "coverage"
	case .Control: return "control"
	case .Release: return "release"
	case .Invalid: return ""
	}
	return ""
}

@(private = "file")
cmd_formal_places :: proc(json: bool) -> int {
	config, _, code := read_verify_config()
	if code != 0 {return code}
	files, file_code := owner_files(true)
	if file_code != 0 {return file_code}
	found := make([dynamic]formal.Place)
	previous := ""
	for path in files {
		if path == previous || !formal_place_file(path) {continue}
		previous = path
		data, err := os.read_entire_file(path, context.allocator)
		if err != nil {return fail(1, "cannot read %s: %v", path, err)}
		places, alloc_err := formal.scan_places(path, string(data), config.outside.starters, context.allocator)
		if alloc_err != nil {out_of_memory()}
		if _, append_err := append(&found, ..places); append_err != nil {out_of_memory()}
	}
	verdicts, err := formal.compare_places(found[:], config.outside.places, context.allocator)
	if err != nil {out_of_memory()}
	status := 0
	mismatches := 0
	for v in verdicts {
		if v.state != .Declared {status = 1; mismatches += 1}
		if json {continue}
		switch v.state {
		case .Declared:
			fmt.printfln("declared %s: %d (%s:%d %s)", v.key, v.found, v.first.key, v.first.line, v.first.words)
		case .New:
			fmt.printfln("new %s:%d: found %d: %s", v.key, v.first.line, v.found, v.first.words)
		case .Changed:
			fmt.printfln("changed %s:%d: found %d, declared %d: %s", v.key, v.first.line, v.found, v.declared, v.first.words)
		case .Stale:
			fmt.printfln("stale %s: found 0, declared %d", v.key, v.declared)
		}
	}
	if !json {
		for place in found {fmt.printfln("  %s:%d: %s", place.key, place.line, place.words)}
		fmt.printfln("raven formal places: %d places in %d keys, %d differing keys", len(found), len(verdicts), mismatches)
		return status
	}
	starters := make([]Json_Data, len(config.outside.starters))
	for starter, i in config.outside.starters {starters[i] = starter}
	places := make([dynamic]Json_Pair)
	for v in verdicts {
		if v.state == .Stale {continue}
		reason, why := "", ""
		for entry in config.outside.places {
			if entry.key == v.key {reason, why = formal_place_reason(entry.reason), entry.why; break}
		}
		fields := make([]Json_Pair, 3)
		fields[0] = {"count", Json_Number_Int(fmt.aprintf("%d", v.found))}
		fields[1] = {"reason", reason}
		fields[2] = {"why", why}
		if _, alloc_err := append(&places, Json_Pair{v.key, Json_Dict(fields)}); alloc_err != nil {out_of_memory()}
	}
	fmt.println(json_dumps(Json_Dict{{"starters", Json_List(starters)}, {"places", Json_Dict(places[:])}}, 2))
	return status
}

@(private = "file")
require_append :: proc(items: ^[dynamic]$T, item: T) {
	// lifetime: items belongs to the caller; the command arena owns its backing allocation.
	if _, err := append(items, item); err != nil {out_of_memory()}
}

@(private = "file")
require_csv :: proc(text: string, items: ^[dynamic]string) -> bool {
	if text == "" || strings.has_suffix(text, ",") {return false}
	rest := text
	for item in strings.split_iterator(&rest, ",") {
		if item == "" {return false}
		require_append(items, item)
	}
	return true
}

@(private = "file")
require_args :: proc(args: []string) -> (need: formal.Requirement, code: int) {
	if len(args) < 2 || (args[0] != "model" && args[0] != "proof") {return {}, fail(2, "%s", FORMAL_USAGE)}
	need.proof = args[0] == "proof"
	need.path, code = selection_operand(args[1])
	if code != 0 {return}
	if (need.proof && !strings.has_suffix(need.path, ".lean")) || (!need.proof && !strings.has_suffix(need.path, ".qnt")) {
		return {}, fail(2, "expected a %s path", ".lean proof" if need.proof else ".qnt model")
	}
	seeds := make([dynamic]int)
	runs := make([dynamic]string)
	verify := make([dynamic]string)
	refute := make([dynamic]string)
	witnesses := make([dynamic]formal.Witness)
	for i := 2; i < len(args); i += 2 {
		flag := args[i]
		if i+1 >= len(args) || args[i+1] == "" {return {}, fail(2, "%s needs a value", flag)}
		value := args[i+1]
		if need.proof && flag != "--theorems" || !need.proof && flag == "--theorems" {return {}, fail(2, "unexpected %s", flag)}
		switch flag {
		case "--theorems", "--samples", "--steps", "--traces", "--seed":
			n, ok := strconv.parse_int(value, 10)
			if !ok || n < 0 || (n == 0 && flag != "--seed") {return {}, fail(2, "invalid number for %s", flag)}
			switch flag {
			case "--theorems": need.theorems = n
			case "--samples": need.samples = n
			case "--steps": need.steps = n
			case "--traces": need.traces = n
			case "--seed": require_append(&seeds, n)
			}
		case "--main": need.names.main = value
		case "--invariant": need.names.invariant = value
		case "--init": need.names.init = value
		case "--step": need.names.step = value
		case "--runs", "--verify", "--refute":
			items := &runs if flag == "--runs" else &verify if flag == "--verify" else &refute
			if !require_csv(value, items) {return {}, fail(2, "%s needs a comma-separated list of names", flag)}
		case "--replay":
			need.replay, code = selection_operand(value)
			if code != 0 {return}
		case "--witness":
			name, separator, run := strings.partition(value, "=")
			if separator == "" || name == "" || run == "" {return {}, fail(2, "%s needs W=RUN", flag)}
			require_append(&witnesses, formal.Witness{name, run})
		case: return {}, fail(2, "unknown requirement option %s", flag)
		}
	}
	need.seeds, need.runs, need.verify, need.refute, need.witnesses = seeds[:], runs[:], verify[:], refute[:], witnesses[:]
	return
}

@(private = "file")
cmd_formal_require :: proc(raw: []string) -> int {
	planned := len(raw) > 0 && raw[0] == "--planned"
	args := raw[1:] if planned else raw
	if len(args) == 0 {return fail(2, "%s", FORMAL_USAGE)}
	needs := make([dynamic]formal.Requirement)
	selection := make([dynamic]string)
	start := 0
	for i := 0; i <= len(args); i += 1 {
		if i < len(args) && args[i] != "and" {continue}
		req, code := require_args(args[start:i])
		if code != 0 {return code}
		require_append(&needs, req)
		require_append(&selection, req.path)
		if req.replay != "" {require_append(&selection, req.replay)}
		start = i+1
	}
	project, code := load_project(selection[:])
	if code != 0 {return code}
	plan := project.plan
	if len(plan.unresolved) > 0 {
		for item in plan.unresolved {fmt.eprintfln("raven: %s: %s", item.path, item.reason)}
		return 1
	}
	choices: Verify_Reuse
	passed: []bool
	if !planned {
		if env_code := verify_environment(plan); env_code != 0 {return env_code}
		attempt: Attempt
		out, _ := find_output(&attempt, ".")
		choices = make_verify_reuse(plan, project.config.time, out, false, read_only = true)
		passed = make([]bool, len(plan.parts))
		for choice, i in choices.choices {passed[i] = choice.reusable}
	}
	status := 0
	for need in needs {
		source := ""
		for file in project.sources {if file.path == need.path {source = file.text; break}}
		parts, problem, err := formal.covered(plan, source, need, context.allocator)
		if err != nil {out_of_memory()}
		if problem != "" {
			status = fail(1, "%s: not covered: %s", need.path, problem)
			continue
		}
		if planned {
			fmt.printfln("%s: planned, not shown to have passed", need.path)
			continue
		}
		current, read_err := os.read_entire_file(need.path, context.allocator)
		if read_err != nil || string(current) != source {
			status = fail(1, "%s: source changed while checking coverage", need.path)
			continue
		}
		_, missing, pass_err := formal.covered(plan, source, need, context.allocator, passed)
		if pass_err != nil {out_of_memory()}
		if missing != "" {
			status = 1
			for i in parts {
				choice := choices.choices[i]
				if choice.reusable {continue}
				part := plan.parts[i]
				if choice.reason != "" {
					fail(1, "%s: its pass is not kept: %s", part.path, choice.reason)
				} else {
					fail(1, "%s: no pass for the current files in %s; run: raven verify %s", part.path, choices.output, part.path)
				}
			}
			continue
		}
		kind := "proof" if need.proof else "simulation" if formal.require_simulation(need) else "typecheck"
		fmt.printfln("%s: %s coverage passed", need.path, kind)
	}
	return status
}
