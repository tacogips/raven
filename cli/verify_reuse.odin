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
	reusable, is_local: bool,
	reason, local, from: string,
	odin_runtime: string,
	inputs: string,
}

Reuse_Tool :: enum {Odin, C, Lean, Quint, Evaluator, Veil, Clang}

Reuse_Tool_Info :: struct {
	loaded, apple, real: bool,
	path, invocation, version, root, sdk, problem: string,
	veil: Veil_Settings,
}

Verify_Reuse :: struct {
	plan: formal.Plan,
	budget: formal.Budget,
	allocator: mem.Allocator, // owns everything the state keeps for the whole command
	store, shared: reuse.Store,
	project, unshared, failed_store, output: string,
	lean: Lean_Share,
	fresh, wrote, wrote_shared: bool,
	root, system, embedded, lean_path: string,
	raven_source: support.Hash,
	environment, odin_env: []string,
	trusted_runtime: []rule.Digest,
	tools: [Reuse_Tool]Reuse_Tool_Info,
	apple: Apple_Tools,
	cache: reuse.Cache,
	choices: []Reuse_Choice,
	run_parts, restore: []bool,
}

reuse_query :: proc(path: string, args: ..string) -> (string, bool) {
	if path == "" {return "", false}
	command, alloc_err := make([]string, len(args)+1)
	if alloc_err != nil {return "", false}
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
		if (tool == .C || tool == .Clang) && apple_tools(&state.apple, state.allocator) {
			info.apple = true
			if (tool == .C && apple_path_tool("cc", "/usr/bin/cc") == "/usr/bin/cc") ||
			   (tool == .Clang && state.apple.shim_clang) {
				info.invocation = "/usr/bin/clang" if tool == .Clang else "/usr/bin/cc"
				info.path = state.apple.clang
				info.real = true
			} else if tool == .Clang {
				compiler, valid := apple_compiler_arg(info.path, state.allocator)
				state.apple.compiler = compiler
				if !valid {state.apple.ok = false}
				if override := os.get_env_alloc("ODIN_CLANG_PATH", state.allocator); override != "" {
					info.invocation = absolute(override)
				}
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
			if (tool == .C || tool == .Clang) && !info.apple && info.problem == "" {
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
		if !info.real {reuse.add_required_file(c, info.path, tool = true)}
		if info.invocation != "" && info.invocation != info.path {
			reuse.add_required_file(c, info.invocation, tool = true)
		}
		reuse.add_value(c, fmt.aprintf("version.%v", tool), info.version)
		if tool == .C || tool == .Clang {
			sdk := info.sdk
			if info.apple {
				sdk = apple_key(&state.apple, c.allocator)
				if sdk == "" {reuse.give_up(c, "cannot identify Darwin SDK"); return}
				if tool == .Clang {reuse.add_value(c, "odin-clang", state.apple.compiler)}
			}
			reuse.add_value(c, "sdk", sdk)
		}
		if tool == .Odin {
			reuse.add_tree(c, join_path(info.root, "core"), tool = true)
			reuse.add_tree(c, join_path(info.root, "base"), tool = true)
		}
	case .Evaluator:
		evaluator_inputs(c, info.root)
	case .Veil:
		if refute {
			lock := "present" if path_lexists(info.veil.lock) else "absent"
			reuse.add_value(c, "veil-lock", lock)
		}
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
		if step.problem != "" {reuse.give_up(c, step.problem); return}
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
                           choices: []Reuse_Choice, describe := false) -> Reuse_Choice {
	part := state.plan.parts[index]
	if part.kind == .Setup {return {is_local = true, reason = "setup checks the checkout"}}
	if part.kind == .Tool {return {}}
	c, err := reuse.capture_make(cache, context.allocator)
	if err != nil {return {is_local = true, reason = "out of memory"}}
	defer reuse.capture_destroy(&c)
	reuse.add_value(&c, "kind", kind_word(part.kind))
	is_local := state.shared.dir == "" || kind_is_local(part.kind)
	reuse.add_value(&c, "system", state.system)
	if state.system == "" {reuse.give_up(&c, "cannot identify the operating system")}
	if state.root == "" {reuse.give_up(&c, "cannot identify the project root")}
	reuse.add_value(&c, "raven-source-v1", string(state.raven_source[:]))
	dirs := make([]string, len(state.plan.parts))
	dirs[index] = "@self"
	non_tool := 0
	for need in part.after {
		if state.plan.parts[need].kind == .Tool {continue}
		dirs[need] = fmt.aprintf("@need%d", non_tool)
		if !is_local && c.local == "" && choices[need].is_local {
			reuse.stay_local(&c, "it needs ", part_label(state.plan, need))
		}
		inputs := choices[need].before
		if !inputs.known {
			reuse.give_up(&c, fmt.aprintf("dependency %s has no key", part_label(state.plan, need)))
			break
		}
		reuse.add_digest(&c, fmt.aprintf("need.%d", non_tool), inputs.key, inputs.witness)
		non_tool += 1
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
			if part.lean {lean_part_inputs(state, &c, part.root, part.path)}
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
			if state.apple.ok {reuse_add_tool(state, &c, .Clang)}
		case .Model:
			if part.simulate {
				entry, _ := verify_part_budget(state.budget, state.plan, index)
				reuse.add_value(&c, "simulation-combination-limit", fmt.aprint(formal.combination_limit(state.budget, entry)))
			}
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
	policy := part_env_policy(part)
	if policy.mode == .Unclaimed {reuse.give_up(&c, "the environment of this part is not identified")}
	if !c.failed {
		keyed, removed, env_alloc_err := part_environment(state.environment, policy, context.allocator)
		defer delete(keyed)
		defer delete(removed)
		if env_alloc_err != nil {reuse.give_up(&c, "cannot allocate environment inputs")}
		for item in keyed {
			name, _, value := strings.partition(item, "=")
			tag, tag_err := strings.concatenate({"environment ", name})
			if tag_err != nil {reuse.give_up(&c, "cannot allocate environment input name"); break}
			reuse.add_value(&c, tag, value)
			delete(tag)
		}
	}
	is_local = is_local || c.local != ""
	reuse.add_value(&c, "project", state.root if is_local else state.project)
	before := reuse.capture_end(&c)
	inputs := reuse.capture_describe(&c, before.key, context.allocator) if describe && before.known else ""
	return Reuse_Choice{before = before, reason = c.reason, is_local = is_local, local = c.local, odin_runtime = runtime, inputs = inputs}
}

make_verify_reuse :: proc(plan: formal.Plan, budget: formal.Budget, out: Output, fresh: bool, read_only := false) -> Verify_Reuse {
	cache, cache_err := reuse.cache_make(context.allocator)
	state := Verify_Reuse{
		plan = plan, budget = budget,
		allocator = context.allocator,
		store = reuse.Store{dir = join_path(out.dir, "verify-store/v1")} if out.dir != "" else {},
		fresh = fresh, cache = cache, output = out.dir,
		choices = make([]Reuse_Choice, len(plan.parts)), run_parts = make([]bool, len(plan.parts)),
		restore = make([]bool, len(plan.parts)),
		odin_env = split_flags(os.get_env_alloc("RAVEN_ODIN_FLAGS", context.allocator)),
		lean_path = os.get_env_alloc("LEAN_PATH", context.allocator),
	}
	when ODIN_OS == .Darwin {
		state.apple.read_only = read_only
		state.apple.off = apple_names_target(state.odin_env)
		for part in plan.parts {
			if part.kind == .Build && apple_names_target(part.flags) {state.apple.off = true}
		}
	}
	state.root, _ = os.get_working_directory(context.allocator)
	shared_open(&state, out, !read_only)
	state.cache.project_root = state.root
	state.raven_source = raven_source_identity()
	state.system = verify_system()
	items, env_err := os.environ(context.allocator)
	state.environment = items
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
		choice := Reuse_Choice{is_local = true, reason = "cannot capture environment or allocate input cache"}
		if cache_err == nil && env_err == nil {
			choice = verify_part_inputs(&state, &state.cache, i, state.choices)
		}
		state.choices[i] = choice
	}
	if !fresh {shared_lookup(&state, !read_only)}
	for choice, i in state.choices {
		if plan.parts[i].kind != .Tool {state.run_parts[i] = rule.must_run(choice.reusable, false)}
	}
	for i := len(plan.parts)-1; i >= 0; i -= 1 {
		part := plan.parts[i]
		if !state.run_parts[i] {continue}
		for need in part.after {
			kind := plan.parts[need].kind
			if kind == .Tool {
				state.run_parts[need] = rule.must_run(state.choices[need].reusable, true)
			} else if part.kind == .Replay && (kind == .Build || kind == .Model) && !state.run_parts[need] {
				if !state.restore[need] {
					state.run_parts[need] = rule.must_run(state.choices[need].reusable, !product_held(&state, need))
					state.restore[need] = !state.run_parts[need]
				}
			}
		}
	}
	state.lean = lean_share_make(&state)
	return state
}

recapture_part :: proc(state: ^Verify_Reuse, cache: ^reuse.Cache, choices: []Reuse_Choice, done: []bool, index: int, describe := false) {
	if done[index] {return}
	done[index] = true
	for need in state.plan.parts[index].after {
		if state.plan.parts[need].kind != .Tool {recapture_part(state, cache, choices, done, need)}
	}
	choices[index] = verify_part_inputs(state, cache, index, choices, describe)
}

verify_after_part :: proc(state: ^Verify_Reuse, index, code: int, slow: bool, dir: string) {
	before := state.choices[index].before
	if !before.known {return}
	store := part_store(state, index)
	outcome := rule.outcome_of(i32(code))
	if slow || outcome != .Passed {
		if reuse.store_drop(store, before.key) != .None {state.failed_store = store.dir}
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
	recapture_part(state, &cache, choices, done, index, describe = true)
	if !rule.may_store(outcome, before, choices[index].before) {return}
	record := rule.record_of(outcome, before)
	if !lean_share_passed(state, &cache, index, dir, record) && !product_publish(state, index, dir, record) {
		if reuse.store_put(store, record, part_label(state.plan, index), context.allocator) != .None {
			state.failed_store = store.dir
			return
		}
	}
	reuse.inputs_save(store, part_label(state.plan, index), choices[index].inputs, context.allocator)
	if store.origin == "" {state.wrote = true} else {state.wrote_shared = true}
}

reuse_finish :: proc(state: ^Verify_Reuse) {
	for store, i in ([2]reuse.Store{state.store, state.shared}) {
		if !(state.wrote if i == 0 else state.wrote_shared) {continue}
		keep, err := make([dynamic]rule.Digest, 0, len(state.choices))
		if err != nil {state.failed_store = store.dir; continue}
		complete := true
		for choice in state.choices {
			if !choice.before.known || choice.is_local != (i == 0) {continue}
			if _, push_err := append(&keep, choice.before.key); push_err != nil {
				complete = false
				break
			}
		}
		if !complete || reuse.store_prune(store, keep[:], reuse.STORE_LIMIT, context.allocator) != .None {
			state.failed_store = store.dir
		}
	}
	if state.failed_store != "" {fmt.printfln("note: cannot store passes in %s", state.failed_store)}
}
