package main

// raven verify: the four starter steps, or the formal work of a project.
// See docs/migration/raven-verify.md.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "../formal"

VERIFY_USAGE :: `raven verify [--list] [--jobs N] [PATH...]   run the formal work of a project
raven verify --starter                      run the four starter steps
Without raven.json and without arguments the starter steps run; "raven verify ." checks the
project. PATH selects files or directories below the root. --list only prints what would run.
--jobs N runs at most N parts at a time (1 to 64, default: cores, at most 4).
Exit 0 all passed; 1 a part failed or was blocked, something is unresolved or nothing was found;
2 usage or an invalid raven.json.
raven.json accepts verify and refute lists of invariant names. Checks use Veil by default.
Use raven veil install to prepare Veil. "raven init --verify" writes a starter raven.json.
RAVEN_KEEP_TEST_SCRATCH=1 keeps the run directory below .raven.`

NOTE_STARTER :: "raven: no raven.json: only the starter steps run; raven verify . checks the project"

// What the children of a run must not inherit.
VERIFY_REMOVED_ENV := [?]string{
	"RAVEN_LEAN_SRC", "RAVEN_LEAN_OLEAN", "RAVEN_LEAN_BINDINGS", "RAVEN_LEAN_PACKAGE",
	"RAVEN_LEAN_LIB", "RAVEN_LEAN_OUT", "RAVEN_LEAN_BIN", "RAVEN_RUNNER", "RAVEN_RUNNER_BIN",
	"RAVEN_RUN_DIR", "RAVEN_TRACE_DIR", "RAVEN_IR_NO_ODIN_CHECK",
}

Part_Result :: struct {
	state:   formal.State,
	code:    int,
	seconds: f64,
	log:     string,
}

verify_starter :: proc() -> int {
	if code := cmd_quint({"check"}); code != 0 {
		return code
	}
	if code := cmd_quint({"verify", "specs/counter.qnt", "--invariant", "safe"}); code != 0 {
		return code
	}
	if code := cmd_quint({"test"}); code != 0 {
		return code
	}
	return cmd_lean({"run"})
}

kind_word :: proc(kind: formal.Part_Kind) -> string {
	switch kind {
	case .Setup:
		return "setup"
	case .Tool:
		return "tool"
	case .Bindings:
		return "bindings"
	case .Codegen:
		return "codegen"
	case .Extraction:
		return "extraction"
	case .Proof:
		return "proof"
	case .Definitions:
		return "definitions"
	case .Build:
		return "build"
	case .Model:
		return "model"
	case .Check:
		return "check"
	case .Refute:
		return "refute"
	case .Vectors:
		return "vectors"
	case .Replay:
		return "replay"
	}
	return ""
}

// "kind path", with the detail when two parts share both.
part_label :: proc(plan: formal.Plan, index: int) -> string {
	p := plan.parts[index]
	label := strings.concatenate({kind_word(p.kind), " ", p.path})
	for other, i in plan.parts {
		if i != index && other.kind == p.kind && other.path == p.path {
			return fmt.aprintf("%s (%s)", label, p.detail)
		}
	}
	return label
}

// A selection operand: below the root, existing. "." is everything.
selection_operand :: proc(operand: string) -> (clean: string, code: int) {
	if operand == "" || is_absolute(operand) {
		return "", fail(EXIT_USAGE, "not a path below the root: %q", operand)
	}
	rest := operand
	pieces := make([dynamic]string)
	for {
		piece, more := strings.split_iterator(&rest, "/")
		if !more {break}
		switch piece {
		case "", ".":
		case "..":
			return "", fail(EXIT_USAGE, "not a path below the root: %q", operand)
		case:
			append(&pieces, piece)
		}
	}
	clean = "." if len(pieces) == 0 else strings.join(pieces[:], "/")
	if !os.exists(clean) {return "", fail(EXIT_USAGE, "no such path: %s", operand)}
	return clean, 0
}

Project :: struct {
	plan:    formal.Plan,
	outside: []formal.Finding,
}

// Reads raven.json and the sources and discovers the parts. Writes nothing.
load_project :: proc(selection: []string) -> (project: Project, code: int) {
	config, _, config_code := read_verify_config()
	if config_code != 0 {return project, config_code}
	sources, outside, source_code := project_sources()
	if source_code != 0 {return project, source_code}
	plan, problems, err := formal.discover(sources, config, selection, context.allocator)
	if err != nil {return project, fail(EXIT_FAILURE, "out of memory")}
	if len(problems) > 0 {
		for p in problems {fail(EXIT_USAGE, "%s: %s: %s", CONFIG_FILE, p.path, p.reason)}
		return project, EXIT_USAGE
	}
	kept := make([dynamic]formal.Finding)
	for f in outside {
		keep := len(selection) == 0
		for operand in selection {
			if formal.under(f.path, operand) {keep = true}
		}
		if keep {append(&kept, f)}
	}
	return Project{plan, kept[:]}, 0
}

listed_count :: proc(plan: formal.Plan) -> (n: int) {
	for p in plan.parts {
		if p.kind != .Tool {n += 1}
	}
	return
}

print_inventory :: proc(project: Project) {
	plan := project.plan
	for p in plan.parts {
		if p.kind == .Tool {continue}
		if p.detail == "" {
			fmt.printfln("%-13s%s", kind_word(p.kind), p.path)
		} else {
			fmt.printfln("%-13s%s (%s)", kind_word(p.kind), p.path, p.detail)
		}
	}
	for f in plan.skipped {fmt.printfln("%-13s%s: %s", "skipped", f.path, f.reason)}
	for f in plan.unresolved {fmt.printfln("%-13s%s: %s", "unresolved", f.path, f.reason)}
	for f in project.outside {
		if strings.has_prefix(f.reason, "skipped: ") {
			fmt.printfln("%-13s%s: %s", "skipped", f.path, f.reason[len("skipped: "):])
		} else {
			fmt.printfln("%-13s%s: %s", "not searched", f.path, f.reason)
		}
	}
}

plural :: proc(n: int, word: string) -> string {
	return fmt.aprintf("%d %s%s", n, word, "" if n == 1 else "s")
}

simulated_only :: proc(plan: formal.Plan) -> (n: int) {
	for p in plan.parts {
		if p.kind != .Model || !p.simulate {continue}
		checked := false
		for other in plan.parts {
			if other.kind == .Check && other.path == p.path {checked = true}
		}
		if !checked {n += 1}
	}
	return
}

print_note :: proc(plan: formal.Plan) {
	if n := simulated_only(plan); n > 0 {
		fmt.printfln("note: %s %s simulated only; \"verify\" in raven.json adds a model checker", plural(n, "model"), "was" if n == 1 else "were")
	}
}

selection_text :: proc(selection: []string) -> string {
	return "." if len(selection) == 0 else strings.join(selection, " ")
}

// Directory of part i, NNN-kind below the run directory.
part_directory :: proc(dir: string, plan: formal.Plan, i: int) -> string {
	return fmt.aprintf("%s/%03d-%s", dir, i + 1, kind_word(plan.parts[i].kind))
}

// Removes what passed, keeps what failed and what a failed part was built on.
clean_run :: proc(plan: formal.Plan, dir: string, results: []Part_Result) -> bool {
	if os.get_env_alloc("RAVEN_KEEP_TEST_SCRATCH", context.allocator) == "1" {return true}
	needed := make([]bool, len(plan.parts))
	any_failed := false
	for r, i in results {
		if r.state == .Passed {continue}
		any_failed = true
		if r.state == .Failed {
			for need in plan.parts[i].after {needed[need] = true}
		}
	}
	if !any_failed {
		if os.remove_all(dir) != nil {
			fail(EXIT_FAILURE, "cannot remove %s", dir)
			return false
		}
		return true
	}
	ok := true
	for r, i in results {
		if r.state != .Passed || needed[i] {continue}
		path := part_directory(dir, plan, i)
		if os.is_directory(path) && os.remove_all(path) != nil {
			fail(EXIT_FAILURE, "cannot remove %s", path)
			ok = false
		}
	}
	return ok
}

run_project :: proc(project: Project, selection: []string, jobs: int) -> int {
	plan := project.plan
	if listed_count(plan) == 0 {
		return fail(EXIT_FAILURE, "nothing to verify under %s", selection_text(selection))
	}
	if code := build_paths("prepare"); code != 0 {return code}
	if !mkdir_p(".raven") {return fail(EXIT_FAILURE, "cannot create .raven")}
	for p in plan.parts {
		if p.kind == .Proof || p.kind == .Definitions || p.kind == .Bindings || (p.kind == .Vectors && p.lean) {
			if code := use_mise_lean(); code != 0 {return code}
			break
		}
	}
	dir, dir_err := os.make_directory_temp(".raven", "verify.", context.allocator)
	if dir_err != nil {return fail(EXIT_FAILURE, "cannot create a run directory under .raven: %v", dir_err)}
	// The directory is named relative to the root, whatever the temporary call returned.
	dir = join_path(".raven", basename(dir))
	results, completed := run_plan(plan, dir, jobs)
	if !completed {return EXIT_FAILURE}
	passed, failed, blocked := 0, 0, 0
	for r, i in results {
		switch r.state {
		case .Passed:
			if plan.parts[i].kind != .Tool {passed += 1}
		case .Failed:
			failed += 1
		case .Blocked:
			blocked += 1
		case .Waiting, .Running:
		}
	}
	fmt.printfln("raven verify: %d passed, %d failed, %d blocked, %d unresolved, %d skipped", passed, failed, blocked, len(plan.unresolved), len(plan.skipped))
	print_note(plan)
	for r, i in results {
		p := plan.parts[i]
		if r.state == .Failed {
			fmt.printfln("failed %s: exit %d, log %s", part_label(plan, i), r.code, r.log)
			if p.renew != "" {fmt.printfln("  renew: %s", p.renew)}
		}
		if r.state == .Blocked {
			needs := make([dynamic]string)
			for need in p.after {
				if results[need].state != .Passed {append(&needs, part_label(plan, need))}
			}
			fmt.printfln("blocked %s: needs %s", part_label(plan, i), strings.join(needs[:], ", "))
		}
	}
	cleaned := clean_run(plan, dir, results)
	if failed > 0 || blocked > 0 || len(plan.unresolved) > 0 || !cleaned {return EXIT_FAILURE}
	return 0
}

default_jobs :: proc() -> int {
	return clamp(os.get_processor_core_count(), 1, 4)
}

cmd_verify :: proc(args: []string) -> int {
	list, starter := false, false
	jobs := 0
	operands := make([dynamic]string)
	for i := 0; i < len(args); i += 1 {
		switch arg := args[i]; arg {
		case "--help":
			fmt.println(VERIFY_USAGE)
			return 0
		case "--starter":
			starter = true
		case "--list":
			list = true
		case "--jobs":
			if i + 1 >= len(args) || !is_positive_int(args[i + 1]) {
				fmt.eprintln(VERIFY_USAGE)
				return EXIT_USAGE
			}
			i += 1
			n, ok := strconv.parse_int(args[i], 10)
			if !ok || n > 64 {
				fmt.eprintln(VERIFY_USAGE)
				return EXIT_USAGE
			}
			jobs = n
		case:
			if strings.has_prefix(arg, "-") {
				fmt.eprintln(VERIFY_USAGE)
				return EXIT_USAGE
			}
			append(&operands, arg)
		}
	}
	if starter {
		if len(args) != 1 {
			fmt.eprintln(VERIFY_USAGE)
			return EXIT_USAGE
		}
		return verify_starter()
	}
	if len(args) == 0 {
		if !path_lexists(CONFIG_FILE) {
			fmt.eprintln(NOTE_STARTER)
			return verify_starter()
		}
		if !os.is_file(CONFIG_FILE) {
			return fail(EXIT_USAGE, "%s is not a regular file", CONFIG_FILE)
		}
	}
	when ODIN_OS == .Windows {
		return fail(EXIT_FAILURE, "private verification runs require POSIX directory handles")
	}
	selection := make([dynamic]string)
	all := false
	for operand in operands {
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
	print_inventory(project)
	count := listed_count(project.plan)
	java := 0
	for part in project.plan.parts {
		if part.kind == .Check && part.config.engine.name != .Veil {java += 1}
	}
	suffix := fmt.aprintf("; %d needs Java", java) if java > 0 else ""
	fmt.printfln("raven verify: %s, %d skipped, %d unresolved%s", plural(count, "part"), len(project.plan.skipped), len(project.plan.unresolved), suffix)
	if list {
		print_note(project.plan)
		if count == 0 {return fail(EXIT_FAILURE, "nothing to verify under %s", selection_text(selection[:]))}
		return EXIT_FAILURE if len(project.plan.unresolved) > 0 else 0
	}
	return run_project(project, selection[:], default_jobs() if jobs == 0 else jobs)
}
