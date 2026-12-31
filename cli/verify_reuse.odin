package main

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "../formal"
import "../reuse"
import rule "../reuse/rule"
import "../support"

Reuse_Choice :: struct {
	before: rule.Inputs,
	reusable: bool,
	reason: string,
	odin_runtime: string,
}

Reuse_Tool :: enum {Odin, C, Lean, Quint, Evaluator, Veil, Clang}

Reuse_Tool_Info :: struct {
	loaded: bool,
	path, invocation, version, root, sdk, problem: string,
	veil: Veil_Settings,
}

Verify_Reuse :: struct {
	plan: formal.Plan,
	allocator: mem.Allocator, // owns everything the state keeps for the whole command
	store: reuse.Store,
	fresh, write_failed, wrote: bool,
	root, system, embedded, lean_path: string,
	raven_source: support.Hash,
	environment, odin_env: []string,
	trusted_runtime: []rule.Digest,
	tools: [Reuse_Tool]Reuse_Tool_Info,
	cache: reuse.Cache,
	choices: []Reuse_Choice,
	run_parts: []bool,
}

verify_environment :: proc(plan: formal.Plan) -> int {
	for name in VERIFY_REMOVED_ENV {os.unset_env(name)}
	for p in plan.parts {
		if p.kind == .Proof || p.kind == .Definitions || p.kind == .Bindings || (p.kind == .Vectors && p.lean) {
			return use_mise_lean()
		}
	}
	return 0
}

reuse_env_name :: proc(name: string) -> bool {
	if strings.has_prefix(name, "RAVEN_TOOL_") {return false}
	switch name {
	case "RAVEN_VERIFY_FRESH", "RAVEN_KEEP_TEST_SCRATCH", "RAVEN_QUINT_KEEP_ALL", "RAVEN_OUTPUT_DIR",
	     "RAVEN_LEAN_AUDIT_DIR", "RAVEN_AUDIT_RESULTS", "RAVEN_VERIFY_SLOTS",
	     "RAVEN_VERIFY_SLOT_DIR", "RAVEN_VERIFY_SLOT", "RAVEN_AUDIT_LEAN_PATH",
	     "RAVEN_BUILD_ROOT", "RAVEN_VEIL_HOME", "RAVEN_VEIL_CACHE_GB", "RAVEN_ODIN_FLAGS", "QUINT_HOME":
		return false
	case "SDKROOT", "DEVELOPER_DIR", "MACOSX_DEPLOYMENT_TARGET", "CPATH", "LIBRARY_PATH", "LANG", "LC_ALL", "TZ":
		return true
	}
	for prefix in ([]string{"RAVEN_", "ODIN_", "LEAN_", "QUINT_", "ELAN_", "DENO_", "NODE_", "DYLD_", "LD_"}) {
		if strings.has_prefix(name, prefix) {return true}
	}
	return false
}

reuse_query :: proc(path: string, args: ..string) -> (string, bool) {
	if path == "" {return "", false}
	command := make([]string, len(args)+1)
	command[0] = path
	copy(command[1:], args)
	state, stdout, _, err := os.process_exec(os.Process_Desc{command = command}, context.allocator)
	return string(stdout), err == nil && exit_code_of(state) == 0 && len(stdout) > 0
}

reuse_tool_info :: proc(state: ^Verify_Reuse, tool: Reuse_Tool) -> Reuse_Tool_Info {
	if state.tools[tool].loaded {return state.tools[tool]}
	// lifetime: the entry outlives the caller, whose allocator may be an arena for one part.
	context.allocator = state.allocator
	info := Reuse_Tool_Info{loaded = true}
	name := ""
	switch tool {
	case .Odin: name = "odin"
	case .C: name = "cc"
	case .Clang: name = "clang"
	case .Lean: name = "lean"
	case .Quint: name = "quint"
	case .Evaluator:
		info.root = os.get_env_alloc("QUINT_HOME", context.allocator)
		if info.root == "" {
			home, _ := expand_user_text("~")
			info.root = join_path(home, ".quint")
		}
	case .Veil:
		settings, code := veil_settings()
		if code != 0 {info.problem = "cannot determine Veil home"}
		info.veil = settings
	}
	if name != "" {
		info.path, _ = resolve_real_tool(name)
		info.invocation, _ = find_tool(name)
		if tool == .Clang {
			if override := os.get_env_alloc("ODIN_CLANG_PATH", context.allocator); override != "" {
				info.path, _ = os.get_absolute_path(override, context.allocator)
				info.invocation = info.path
			}
		}
		version_flag := "version" if tool == .Odin else "--version"
		version, version_ok := reuse_query(info.path, version_flag)
		if !version_ok {info.problem = fmt.aprintf("cannot identify %s", name)}
		info.version = version
		if tool == .Odin && info.problem == "" {
			root, root_ok := reuse_query(info.path, "root")
			info.root = strings.trim_space(root)
			if !root_ok || !is_absolute(info.root) {info.problem = "cannot identify Odin root"}
		}
		when ODIN_OS == .Darwin {
			if (tool == .C || tool == .Clang) && info.problem == "" {
				xcrun, _ := resolve_real_tool("xcrun")
				sdk, sdk_ok := reuse_query(xcrun, "--show-sdk-path")
				info.sdk = sdk
				if !sdk_ok {info.problem = "cannot identify Darwin SDK"}
			}
		}
	}
	state.tools[tool] = info
	return info
}

evaluator_inputs :: proc(c: ^reuse.Capture, root: string) {
	found := false
	for name in reuse.add_directory(c, root, false) {
		if !strings.has_prefix(name, "rust-evaluator-") {continue}
		found = true
		reuse.add_tree(c, join_path(root, name), tool = true)
	}
	if !found {reuse.give_up(c, "cannot identify the Quint Rust evaluator")}
}

reuse_add_tool :: proc(state: ^Verify_Reuse, c: ^reuse.Capture, tool: Reuse_Tool, refute := false) {
	if c.failed {return}
	info := reuse_tool_info(state, tool)
	if info.problem != "" {reuse.give_up(c, info.problem); return}
	switch tool {
	case .Odin, .C, .Lean, .Quint, .Clang:
		reuse.add_required_file(c, info.path, tool = true)
		if info.invocation != "" && info.invocation != info.path {
			reuse.add_required_file(c, info.invocation, tool = true)
		}
		reuse.add_value(c, fmt.aprintf("version.%v", tool), info.version)
		if tool == .C || tool == .Clang {reuse.add_value(c, "sdk", info.sdk)}
		if tool == .Odin {
			reuse.add_tree(c, join_path(info.root, "core"), tool = true)
			reuse.add_tree(c, join_path(info.root, "base"), tool = true)
		}
	case .Evaluator:
		evaluator_inputs(c, info.root)
	case .Veil:
		marker := veil_marker(info.veil)
		if !veil_real_directory(info.veil.home) || !os.is_file(marker) {
			if refute {
				reuse.add_file(c, marker)
				reuse.add_value(c, "veil", "absent")
			} else {
				reuse.give_up(c, "Veil has no ready marker")
			}
			return
		}
		reuse.add_required_file(c, marker, tool = true)
		home := info.veil.home
		workspaces := reuse.add_directory(c, join_path(home, "veil"))
		found := false
		for name in workspaces {
			if !veil_workspace_name(name) {continue}
			dir := join_path(join_path(home, "veil"), name)
			built := join_path(dir, ".quint-built")
			if !os.is_file(built) {reuse.add_file(c, built); continue}
			found = true
			for entry in ([]string{".quint-built", "lakefile.lean", "lake-manifest.json", "lean-toolchain", "Quint.lean"}) {
				reuse.add_required_file(c, join_path(dir, entry), tool = true)
			}
			for entry in reuse.add_directory(c, join_path(dir, "Quint"), false) {
				if strings.has_suffix(entry, ".lean") {
					reuse.add_required_file(c, join_path(join_path(dir, "Quint"), entry), tool = true)
				}
			}
		}
		if !found {reuse.give_up(c, "cannot identify the Veil workspace")}
		evaluator_inputs(c, home)
		if refute && os.is_file(marker) {reuse.add_value(c, "refute-evaluator", "veil")}
	}
}

odin_input_flags :: proc(c: ^reuse.Capture, flags: []string, collections: ^[dynamic]formal.Path_Pair) {
	for word in flags {
		if strings.has_prefix(word, "-collection:") {
			pair := word[len("-collection:"):]
			equal := strings.index_byte(pair, '=')
			if equal <= 0 || equal == len(pair)-1 {
				reuse.give_up(c, fmt.aprintf("cannot resolve Odin flag %s", word))
				return
			}
			if _, err := append(collections, formal.Path_Pair{pair[:equal], pair[equal+1:]}); err != nil {
				reuse.give_up(c, "out of memory")
				return
			}
			continue
		}
		switch word {
		case "-debug", "-vet", "-strict-style", "-disable-assert", "-no-bounds-check":
			continue
		}
		allowed := false
		for prefix in ([]string{"-define:", "-custom-attribute:", "-o:", "-vet-", "-target:", "-microarch:", "-sanitize:", "-thread-count:"}) {
			if strings.has_prefix(word, prefix) {allowed = true; break}
		}
		if !allowed {
			reuse.give_up(c, fmt.aprintf("cannot identify inputs of Odin flag %s", word))
			return
		}
	}
}

part_odin_inputs :: proc(state: ^Verify_Reuse, c: ^reuse.Capture, part: formal.Part) -> string {
	collections, err := make([dynamic]formal.Path_Pair, context.allocator)
	if err != nil {reuse.give_up(c, "out of memory"); return ""}
	defer delete(collections)
	operand := part.path
	if part.kind == .Build {
		odin_input_flags(c, state.odin_env, &collections)
		odin_input_flags(c, part.flags, &collections)
	} else {
		operand = part.source
		advanced := false
		for flag in part.flags {
			if flag == "--fragment=advanced" {advanced = true}
			if flag == "--fragment=core" {advanced = false}
		}
		if advanced {
			root := os.get_env_alloc("RAVEN_SPEC_ROOT", context.allocator)
			if root == "" {
				if os.is_directory("tests/parity_native/spec") {
					root = "tests/parity_native"
				} else if state.embedded != "" {
					root = join_path(state.embedded, "tests/parity_native")
				}
			}
			if root == "" {reuse.give_up(c, "cannot identify the raven: collection"); return ""}
			if _, push_err := append(&collections, formal.Path_Pair{"raven", root}); push_err != nil {
				reuse.give_up(c, "out of memory")
				return ""
			}
			if os.is_directory(root) || root != join_path(state.embedded, "tests/parity_native") {
				reuse.add_tree(c, root)
			}
		}
		for word, i in state.odin_env {
			reuse.add_value(c, fmt.aprintf("odin-flag.%d", i), word)
		}
		odin_input_flags(c, state.odin_env, &collections)
		if os.is_directory("ir/cmd") {reuse.add_tree(c, "ir")}
	}
	reuse.trust_runtime_sources(c, state.trusted_runtime)
	used := reuse.add_odin(c, operand, collections[:], part.kind == .Build)
	reuse_add_tool(state, c, .Odin)
	if !c.failed {
		root := state.tools[.Odin].root
		if used.vendor {reuse.add_tree(c, join_path(root, "vendor"), tool = true)}
		if used.shared {reuse.add_tree(c, join_path(root, "shared"), tool = true)}
	}
	return used.runtime
}

lean_part_inputs :: proc(state: ^Verify_Reuse, c: ^reuse.Capture, root, file: string, compiled_only := false) {
	if state.lean_path != "" {reuse.give_up(c, "LEAN_PATH is set"); return}
	reuse.add_lean(c, root, file, compiled_only = compiled_only)
	reuse_add_tool(state, c, .Lean)
	if c.failed {return}
	audit := audit_toolchain(audit_lean_command())
	if audit.exe != "" {
		reuse.add_digest(c, "lean-audit-program", audit.key)
	} else {
		reuse.add_value(c, "lean-audit-program", "interpreted")
	}
}

step_inputs :: proc(c: ^reuse.Capture, steps: []Step) {
	for step, i in steps {
		for arg, j in step.argv {reuse.add_value(c, fmt.aprintf("step.%d.argv.%d", i, j), arg)}
		for arg, j in step.env {reuse.add_value(c, fmt.aprintf("step.%d.env.%d", i, j), arg)}
		for path, j in step.runner_traces {reuse.add_value(c, fmt.aprintf("step.%d.traces.%d", i, j), path)}
		for value, j in ([]string{step.write_path, step.write_text, step.copy_from, step.copy_to,
		                          step.make_dir, step.count_dir, step.run_traces, fmt.aprint(step.count)}) {
			reuse.add_value(c, fmt.aprintf("step.%d.field.%d", i, j), value)
		}
	}
}

verify_part_inputs :: proc(state: ^Verify_Reuse, cache: ^reuse.Cache, index: int,
                           choices: []Reuse_Choice) -> Reuse_Choice {
	part := state.plan.parts[index]
	if part.kind == .Setup {return {reason = "setup checks the checkout"}}
	if part.kind == .Tool {return {}}
	c, err := reuse.capture_make(cache, context.allocator)
	if err != nil {return {reason = "out of memory"}}
	defer reuse.capture_destroy(&c)
	reuse.add_value(&c, "kind", kind_word(part.kind))
	reuse.add_value(&c, "project", state.root)
	reuse.add_value(&c, "system", state.system)
	if state.system == "" {reuse.give_up(&c, "cannot identify the operating system")}
	if state.root == "" {reuse.give_up(&c, "cannot identify the project root")}
	reuse.add_value(&c, "raven-source-v1", string(state.raven_source[:]))
	for item in state.environment {reuse.add_value(&c, "environment", item)}
	dirs := make([]string, len(state.plan.parts))
	dirs[index] = "@self"
	for need, j in part.after {
		dirs[need] = fmt.aprintf("@need%d", j)
		if state.plan.parts[need].kind == .Tool {continue}
		inputs := choices[need].before
		if !inputs.known {
			reuse.give_up(&c, fmt.aprintf("dependency %s has no key", part_label(state.plan, need)))
			break
		}
		reuse.add_digest(&c, fmt.aprintf("need.%d", j), inputs.key, inputs.witness)
	}
	if !c.failed {step_inputs(&c, part_steps(part, state.plan, dirs, index, "@raven", state.odin_env))}
	runtime := ""
	if !c.failed {
		switch part.kind {
		case .Setup, .Tool:
		case .Codegen:
			text := reuse.add_source(&c, part.path)
			if !c.failed {
				manifest, problem, failure := read_manifest(part.path, transmute([]byte)text)
				if problem != "" || failure.kind != "" {
					reuse.give_up(&c, "cannot read codegen manifest")
				} else {
					reuse.add_quint(&c, manifest.spec)
					dir := dirname(part.path)
					for name in reuse.add_directory(&c, dir) {
						if strings.has_prefix(name, manifest.prefix) && strings.has_suffix(name, ".gen.odin") {
							reuse.add_required_file(&c, join_path(dir, name))
						}
					}
				}
			}
			reuse_add_tool(state, &c, .Quint)
		case .Extraction:
			part_odin_inputs(state, &c, part)
			reuse.add_required_file(&c, part.path)
		case .Vectors:
			part_odin_inputs(state, &c, part)
			if part.lean {lean_part_inputs(state, &c, dirname(part.path), part.path)}
			else {
				reuse.add_quint(&c, part.path)
				reuse_add_tool(state, &c, .Quint)
				reuse_add_tool(state, &c, .Evaluator)
			}
		case .Proof, .Definitions:
			lean_part_inputs(state, &c, part.root, part.path, compiled_only = true)
		case .Bindings:
			reuse.add_required_file(&c, part.path)
			lean_part_inputs(state, &c, part.root, part.source, compiled_only = true)
		case .Build:
			runtime = part_odin_inputs(state, &c, part)
			reuse_add_tool(state, &c, .C)
		case .Model:
			reuse.add_quint(&c, part.path)
			reuse_add_tool(state, &c, .Quint)
			reuse_add_tool(state, &c, .Evaluator)
		case .Check:
			if part.config.engine.name != .Veil {
				reuse.give_up(&c, "Java checkers are not identified")
			} else {
				reuse.add_quint(&c, part.path)
				reuse_add_tool(state, &c, .Quint)
				reuse_add_tool(state, &c, .Veil)
			}
		case .Refute:
			reuse.add_quint(&c, part.path)
			reuse_add_tool(state, &c, .Quint)
			reuse_add_tool(state, &c, .Veil, refute = true)
			settings := state.tools[.Veil].veil
			if !veil_real_directory(settings.home) || !os.is_file(veil_marker(settings)) {
				reuse_add_tool(state, &c, .Evaluator)
			}
		case .Replay:
			for file in part.files {reuse.add_required_file(&c, file)}
			if part.inputs_declared {
				for path in part.runtime {reuse.add_tree(&c, path)}
			} else {
				for need in part.after {
					if choices[need].odin_runtime != "" {
						reuse.give_up(&c, fmt.aprintf("%s; list what the replay reads under replays.%s.inputs in raven.json", choices[need].odin_runtime, part.path))
						break
					}
				}
			}
		}
	}
	return Reuse_Choice{before = reuse.capture_end(&c), reason = c.reason, odin_runtime = runtime}
}

make_verify_reuse :: proc(plan: formal.Plan, out: Output, fresh: bool) -> Verify_Reuse {
	cache, cache_err := reuse.cache_make(context.allocator)
	state := Verify_Reuse{
		plan = plan,
		allocator = context.allocator,
		store = reuse.Store{join_path(out.dir, "verify-store/v1")} if out.dir != "" else {},
		fresh = fresh, cache = cache,
		choices = make([]Reuse_Choice, len(plan.parts)), run_parts = make([]bool, len(plan.parts)),
		odin_env = split_flags(os.get_env_alloc("RAVEN_ODIN_FLAGS", context.allocator)),
		lean_path = os.get_env_alloc("LEAN_PATH", context.allocator),
	}
	state.root, _ = os.get_working_directory(context.allocator)
	state.cache.project_root = state.root
	state.raven_source = raven_source_identity()
	state.system = verify_system()
	items, env_err := os.environ(context.allocator)
	env := make([dynamic]string)
	for item in items {
		equal := strings.index_byte(item, '=')
		if equal > 0 && reuse_env_name(item[:equal]) {append(&env, item)}
	}
	state.environment = env[:]
	if files, err := support.import_files(context.allocator); err == .None {
		state.trusted_runtime = make([]rule.Digest, len(files))
		for file, i in files {state.trusted_runtime[i] = reuse.content_digest(string(file.data))}
	}
	if out.dir != "" {
		if files, err := support.tool_files(context.allocator); err == .None {
			name := support.tree_name(files)
			state.embedded = fmt.aprintf("%s/%s/%s", out.dir, TREE_PARENT, string(name[:]))
		}
	}
	for part, i in plan.parts {
		if part.kind == .Tool {continue}
		choice := Reuse_Choice{reason = "cannot capture environment or allocate input cache"}
		if cache_err == nil && env_err == nil {
			choice = verify_part_inputs(&state, &state.cache, i, state.choices)
		}
		record: rule.Record
		if !fresh && choice.before.known {
			record = reuse.store_lookup(state.store, choice.before.key, context.allocator)
		}
		choice.reusable = rule.may_reuse(fresh, choice.before, record)
		state.choices[i] = choice
		state.run_parts[i] = rule.must_run(choice.reusable, false)
	}
	for i := len(plan.parts)-1; i >= 0; i -= 1 {
		part := plan.parts[i]
		if !state.run_parts[i] {continue}
		for need in part.after {
			kind := plan.parts[need].kind
			if kind == .Tool || (part.kind == .Replay && (kind == .Build || kind == .Model)) {
				state.run_parts[need] = rule.must_run(state.choices[need].reusable, true)
			}
		}
	}
	return state
}

@(private = "file")
replay_input_advice :: proc(state: ^Verify_Reuse, replays: []formal.Replay_Config, index: int) {
	part := state.plan.parts[index]
	if part.kind != .Replay || part.inputs_declared {return}
	suffix := fmt.aprintf("; list what the replay reads under replays.%s.inputs in raven.json", part.path)
	if !strings.has_suffix(state.choices[index].reason, suffix) {return}
	for earlier, i in state.plan.parts[:index] {
		if earlier.kind == .Replay && earlier.path == part.path && state.run_parts[i] &&
		   strings.has_suffix(state.choices[i].reason, suffix) {return}
	}

	fields: [3]Json_Pair
	count := 0
	for replay in replays {
		if replay.path != part.path {continue}
		for option, field in ([2][]string{replay.models, replay.flags}) {
			if len(option) == 0 {continue}
			items, err := make([]Json_Data, len(option))
			if err != nil {return}
			for word, i in option {items[i] = word}
			fields[count] = Json_Pair{"models" if field == 0 else "flags", Json_List(items)}
			count += 1
		}
		break
	}
	fields[count] = Json_Pair{"inputs", Json_List(nil)}
	entries := Json_Dict{{part.path, Json_Dict(fields[:count+1])}}
	fmt.println("  if it reads only its traces, add (otherwise put its files and directories in the list):")
	fmt.println(" ", json_dumps(Json_Dict{{"version", Json_Number_Int("1")}, {"replays", entries}}))
}

reuse_list :: proc(state: ^Verify_Reuse, replays: []formal.Replay_Config) {
	ran, reused := 0, 0
	for part, i in state.plan.parts {
		if part.kind == .Tool {continue}
		label := part_label(state.plan, i)
		choice := state.choices[i]
		if !state.run_parts[i] {
			fmt.printfln("would reuse  %s", label)
			reused += 1
			continue
		}
		ran += 1
		reason := "no stored pass for these inputs"
		if state.fresh {reason = "--fresh"}
		else if choice.reason != "" {reason = fmt.aprintf("cannot be reused: %s", choice.reason)}
		else if choice.reusable {reason = "a replay that runs needs it"}
		fmt.printfln("would run    %s: %s", label, reason)
		if !state.fresh {replay_input_advice(state, replays, i)}
	}
	fmt.printfln("raven verify: %d would run, %d would be reused", ran, reused)
}

reuse_announcements :: proc(state: ^Verify_Reuse, replays: []formal.Replay_Config) -> bool {
	something_runs := false
	for part, i in state.plan.parts {
		if part.kind == .Tool {continue}
		if !state.run_parts[i] {
			fmt.printfln("reused  %s", part_label(state.plan, i))
		} else {
			something_runs = true
			if reason := state.choices[i].reason; reason != "" {
				fmt.printfln("note: %s cannot be reused: %s", part_label(state.plan, i), reason)
				replay_input_advice(state, replays, i)
			}
		}
	}
	return something_runs
}

recapture_part :: proc(state: ^Verify_Reuse, cache: ^reuse.Cache, choices: []Reuse_Choice, done: []bool, index: int) {
	if done[index] {return}
	done[index] = true
	for need in state.plan.parts[index].after {
		if state.plan.parts[need].kind != .Tool {recapture_part(state, cache, choices, done, need)}
	}
	choices[index] = verify_part_inputs(state, cache, index, choices)
}

verify_after_part :: proc(state: ^Verify_Reuse, index, code: int, slow: bool) {
	before := state.choices[index].before
	if !before.known {return}
	outcome := rule.outcome_of(i32(code))
	if slow || outcome != .Passed {
		if reuse.store_drop(state.store, before.key) != .None {state.write_failed = true}
	}
	if slow || !rule.may_store(outcome, before, before) {return}
	// lifetime: local arena owns the post-run capture until the decision below.
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {return}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	cache, err := reuse.cache_make(context.allocator)
	if err != nil {return}
	cache.previous = &state.cache
	cache.project_root = state.root
	choices, choices_err := make([]Reuse_Choice, len(state.plan.parts), context.allocator)
	done, done_err := make([]bool, len(state.plan.parts), context.allocator)
	if choices_err != nil || done_err != nil {return}
	recapture_part(state, &cache, choices, done, index)
	if !rule.may_store(outcome, before, choices[index].before) {return}
	record := rule.record_of(outcome, before)
	pending, begin_err := reuse.store_begin(state.store, record, part_label(state.plan, index), context.allocator)
	if begin_err != .None || reuse.store_publish(&pending) != .None {
		reuse.store_discard(&pending)
		state.write_failed = true
		return
	}
	state.wrote = true
}

reuse_finish :: proc(state: ^Verify_Reuse) {
	if state.wrote {
		keep := make([dynamic]rule.Digest)
		for choice in state.choices {
			if choice.before.known {append(&keep, choice.before.key)}
		}
		if reuse.store_prune(state.store, keep[:], reuse.STORE_LIMIT, context.allocator) != .None {state.write_failed = true}
	}
	if state.write_failed {fmt.printfln("note: cannot store passes in %s", state.store.dir)}
}
