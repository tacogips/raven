package main

// The child processes of one part (design 5.3). Pure: the files and processes are the
// business of the runner.

import "core:fmt"
import "core:strings"
import "../formal"

Step :: struct {
	argv:          []string, // empty: no process
	env:           []string,
	write_path:    string,
	write_text:    string,
	copy_from:     string,
	copy_to:       string,
	make_dir:      string,
	count_dir:     string,   // after the process: the number of *.itf.json there
	problem:       string, // when the step could not be prepared
	count:         int,      // -1: at least one
	runner_traces: []string, // directories whose sorted *.itf.json are appended to argv at start
	probe, simulates: bool,
	run_traces:    string,   // the same for D/runs, without traces whose vars is empty; "" for none
}

WARM_MODEL :: "module warm {\n  var x: int\n  action init = x' = 0\n  action step = x' = x\n  val safe = x == 0\n}\n"

// R lean olean for each local import, then the bindings command itself (with or without
// --check), all with the environment of the bindings file.
bindings_steps :: proc(part: formal.Part, dir, raven: string, check: bool) -> []Step {
	steps := make([dynamic]Step)
	olean := join_path(dir, "olean")
	for import_path in part.imports {
		file := import_path if part.root == "." else join_path(part.root, import_path)
		env := make([dynamic]string)
		append(&env, fmt.aprintf("RAVEN_LEAN_SRC=%s", part.root), fmt.aprintf("RAVEN_LEAN_OLEAN=%s", olean))
		append(&steps, Step{argv = arguments(raven, "lean", "olean", file), env = env[:]})
	}
	env := make([dynamic]string)
	append(
		&env,
		fmt.aprintf("RAVEN_LEAN_SRC=%s", part.root),
		fmt.aprintf("RAVEN_LEAN_OLEAN=%s", olean),
		fmt.aprintf("RAVEN_LEAN_OUT=%s", join_path(dir, "out")),
		fmt.aprintf("RAVEN_LEAN_LIB=%s", part.library),
		fmt.aprintf("RAVEN_LEAN_PACKAGE=%s", part.package_name),
		fmt.aprintf("RAVEN_LEAN_BINDINGS=%s", part.path),
	)
	argv := make([dynamic]string)
	append(&argv, raven, "lean", "bindings")
	if check {append(&argv, "--check")}
	append(&argv, part.source)
	append(&steps, Step{argv = argv[:], env = env[:]})
	return steps[:]
}

arguments :: proc(items: ..string) -> []string {
	out := make([]string, len(items))
	copy(out, items)
	return out
}

// odin_env holds the words of RAVEN_ODIN_FLAGS.
part_steps :: proc(part: formal.Part, plan: formal.Plan, dirs: []string, index: int, raven: string, odin_env: []string) -> []Step {
	d := dirs[index]
	steps := make([dynamic]Step)
	argv := make([dynamic]string)
	switch part.kind {
	case .Setup:
		append(&steps, Step{argv = arguments(raven, "init", "--check")})
	case .Tool:
		switch part.tool {
		case .Worker:
			append(&steps, Step{argv = arguments(raven, "ir", "build-worker")})
		case .Quint:
			warm := join_path(d, "warm.qnt")
			append(&steps, Step{
				write_path = warm,
				write_text = WARM_MODEL,
				argv       = arguments("quint", "run", warm, "--backend", "rust", "--invariant", "safe", "--max-samples", "1", "--max-steps", "1", "--seed", "1", "--verbosity", "1"),
			})
		case .Tlc, .Apalache:
			warm := join_path(d, "warm.qnt")
			append(&steps, Step{
				write_path = warm,
				write_text = WARM_MODEL,
				argv       = arguments(raven, "quint", "verify", warm, "--backend", part.path, "--invariant", "safe", "--max-steps", "1"),
			})
		case .Veil:
			append(&steps, Step{argv = arguments(raven, "veil", "install", "--check")})
		case .None, .Witnesses, .Simulations:
		}
	case .Extraction:
		command := "check-lean" if part.lean else "check-quint"
		append(&argv, raven, "ir", command)
		append(&argv, ..part.flags)
		append(&argv, "--module", part.module, part.source, part.path)
		append(&steps, Step{argv = argv[:]})
	case .Bindings:
		return bindings_steps(part, d, raven, true)
	case .Codegen:
		append(&steps, Step{argv = arguments(raven, "quint", "check-codegen", part.path)})
	case .Proof, .Definitions:
		env := make([dynamic]string)
		append(&env, fmt.aprintf("RAVEN_LEAN_SRC=%s", part.root), fmt.aprintf("RAVEN_LEAN_OLEAN=%s", join_path(d, "olean")))
		action := "prove" if part.kind == .Proof else "olean"
		append(&steps, Step{argv = arguments(raven, "lean", action, part.path), env = env[:]})
	case .Build:
		append(&argv, "odin", "build", part.path, fmt.aprintf("-out:%s", join_path(d, "runner")), "-o:none", IR_ATTRIBUTE)
		append(&argv, ..odin_env)
		append(&argv, ..part.flags)
		append(&steps, Step{argv = argv[:]})
	case .Model:
		c := part.config
		if part.simulate {
			append(&steps, ..simulation_steps(part, d, raven, nil))
		} else {
			append(&steps, Step{argv = arguments(raven, "quint", "check", part.path)})
		}
		if len(part.runs) > 0 || c.runs != "" {
			runs := join_path(d, "runs")
			match := c.runs
			if match == "" {match = strings.concatenate({"^(", strings.join(part.runs, "|"), ")$"})}
			append(&steps, Step{
				make_dir  = runs,
				argv      = arguments("quint", "test", part.path, "--main", part.module, "--match", match, "--backend", "rust", "--seed", simulation_seed(c), "--out-itf", strings.concatenate({runs, "/{test}.itf.json"})),
				count_dir = runs,
				count     = -1 if c.runs != "" else len(part.runs),
			})
		}
	case .Check:
		c := part.config
		append(&argv, raven, "quint", "verify", part.path, "--main", part.module, "--init", c.init, "--step", c.step, "--invariants")
		append(&argv, ..c.verify)
		if c.engine.set {
			append(&argv, "--backend", formal.engine_name(c.engine.name))
			if c.engine.name == .Apalache {append(&argv, "--max-steps", fmt.aprint(c.engine.max_steps))}
		}
		append(&steps, Step{argv = argv[:]})
	case .Refute:
		c := part.config
		append(&argv, raven, "quint", "refute", part.path, part.property, "--main", part.module, "--init", c.init, "--step", c.step)
		if c.seed != 0 {append(&argv, "--seed", fmt.aprint(c.seed))}
		append(&steps, Step{argv = argv[:]})
	case .Vectors:
		if part.lean {
			olean := join_path(d, "olean")
			root := part.root
			stem := strings.trim_suffix(formal.lean_module_relative(root, part.path), ".lean")
			module, _ := strings.replace_all(stem, "/", ".")
			env := make([dynamic]string)
			append(&env, fmt.aprintf("RAVEN_LEAN_SRC=%s", root), fmt.aprintf("RAVEN_LEAN_OLEAN=%s", olean))
			append(&steps, Step{argv = arguments(raven, "lean", "olean", part.path), env = env[:]})
			vectors := join_path(d, "Vectors.lean")
			append(&argv, raven, "ir", "lean-vectors")
			append(&argv, ..part.flags)
			append(&argv, "--module", part.module, "--import", module, part.source, "-o", vectors)
			append(&steps, Step{argv = argv[:]})
			lean_env := make([dynamic]string)
			append(&lean_env, fmt.aprintf("LEAN_PATH=%s", absolute(olean)))
			append(&steps, Step{argv = arguments("lean", "-DwarningAsError=true", vectors), env = lean_env[:]})
		} else {
			copy_to := join_path(d, fmt.aprintf("%s.qnt", part.module))
			vectors_name := fmt.aprintf("%s_vectors", part.module)
			vectors := join_path(d, fmt.aprintf("%s.qnt", vectors_name))
			append(&argv, raven, "ir", "quint-vectors")
			append(&argv, ..part.flags)
			append(&argv, "--module", part.module, part.source, "-o", vectors)
			append(&steps, Step{copy_from = part.path, copy_to = copy_to, argv = argv[:]})
			append(&steps, Step{argv = arguments("quint", "test", vectors, "--main", vectors_name, "--match", "vec_.*", "--backend", "rust")})
		}
	case .Replay:
		runner := ""
		model_dir := ""
		simulate, has_runs := false, false
		for need in part.after {
			#partial switch plan.parts[need].kind {
			case .Build:
				runner = join_path(dirs[need], "runner")
			case .Model:
				model_dir = dirs[need]
				simulate = plan.parts[need].simulate
				has_runs = len(plan.parts[need].runs) > 0 || plan.parts[need].config.runs != ""
			}
		}
		append(&argv, runner)
		if part.source == "" {
			append(&argv, ..part.files)
			append(&steps, Step{argv = argv[:]})
		} else {
			step := Step{argv = argv[:]}
			if simulate {
				from := make([]string, 1)
				from[0] = join_path(model_dir, "random")
				step.runner_traces = from
			}
			if has_runs {step.run_traces = join_path(model_dir, "runs")}
			append(&steps, step)
		}
	}
	return steps[:]
}

simulation_seed :: proc(config: formal.Model_Config) -> string {
	return fmt.aprint(config.seed if config.seed != 0 else formal.DEFAULT_SEED)
}

simulation_step :: proc(part: formal.Part, dir: string, names: []string) -> Step {
	c := part.config
	argv, err := make([dynamic]string)
	if err != nil {return Step{problem = "cannot allocate simulation command"}}
	if _, e := append(&argv, "quint", "run", part.path, "--main", part.module, "--init", c.init, "--step", c.step); e != nil {return Step{problem = "cannot allocate simulation command"}}
	if len(names) == 0 {
		if _, e := append(&argv, "--invariant", c.invariant); e != nil {return Step{problem = "cannot allocate simulation command"}}
	} else {
		if _, e := append(&argv, "--invariants"); e != nil {return Step{problem = "cannot allocate simulation command"}}
		if _, e := append(&argv, ..names); e != nil {return Step{problem = "cannot allocate simulation command"}}
	}
	if _, e := append(&argv, "--max-samples", fmt.aprint(c.samples), "--max-steps", fmt.aprint(c.steps),
		"--seed", simulation_seed(c), "--backend", "rust", "--verbosity", "1"); e != nil {return Step{problem = "cannot allocate simulation command"}}
	step := Step{simulates = true}
	if part.traces {
		random := join_path(dir, "random")
		if _, e := append(&argv, "--n-traces", fmt.aprint(c.traces), "--out-itf", strings.concatenate({random, "/{seq}.itf.json"})); e != nil {
			return Step{problem = "cannot allocate simulation command"}
		}
		step.make_dir, step.count_dir, step.count = random, random, c.traces
	}
	// safety: argv belongs to the command arena and is never released separately.
	step.argv = argv[:]
	return step
}

@(private = "file")
simulation_steps :: proc(part: formal.Part, dir, raven: string, names: []string) -> []Step {
	steps, err := make([]Step, 3)
	if err != nil {out_of_memory()}
	c := part.config
	steps[0] = Step{argv = arguments(raven, "quint", "check", part.path, "--main", part.module,
		"--init", c.init, "--step", c.step, "--found", join_path(dir, "choices"))}
	steps[1] = Step{probe = true, argv = arguments("quint", "run", part.path, "--main", part.module,
		"--init", c.init, "--step", c.step, "--no-invariant", "--max-samples", "1",
		"--max-steps", fmt.aprint(c.steps), "--seed", simulation_seed(c), "--n-threads", "1",
		"--backend", "rust", "--verbosity", "2")}
	steps[2] = simulation_step(part, dir, names)
	return steps
}

Together :: struct {
	names: []string, // one report per group part, owned by the command arena
	stopped: []string,
}

short_steps :: proc(part: formal.Part, plan: formal.Plan, dirs: []string, index: int, raven: string,
	odin_env: []string, decided: Together) -> (steps: []Step, short: bool) {
	if part.kind == .Refute {
		if group, found := formal.together_of(plan, index); found {
			if strings.contains(decided.names[group], fmt.aprintf("\n%s\n", part.property)) {return nil, true}
		}
	}
	full := part_steps(part, plan, dirs, index, raven, odin_env)
	if part.kind != .Model || len(full) < 2 {return full, false}
	if !part.simulate {return full[1:], true}
	if group, found := formal.together_of(plan, index); found && decided.names[group] != "" {
		return full[3:], true
	}
	return full, false
}

group_steps :: proc(part: formal.Part, dir, raven: string, names: []string) -> []Step {
	if part.tool == .Simulations {
		return simulation_steps(part, dir, raven, names)
	}
	argv, err := make([dynamic]string)
	if err != nil {return nil}
	if _, e := append(&argv, raven, "quint", "refute", part.path); e != nil {return nil}
	if _, e := append(&argv, ..names); e != nil {return nil}
	c := part.config
	if _, e := append(&argv, "--main", part.module, "--init", c.init, "--step", c.step,
		"--witnessed", join_path(dir, "witnessed")); e != nil {return nil}
	if c.seed != 0 {
		if _, e := append(&argv, "--seed", fmt.aprint(c.seed)); e != nil {return nil}
	}
	steps, alloc_err := make([]Step, 1)
	if alloc_err != nil {return nil}
	// safety: argv belongs to the command arena and is never released separately.
	steps[0] = Step{argv = argv[:]}
	return steps
}
