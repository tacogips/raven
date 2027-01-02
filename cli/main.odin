package main

// raven: one native binary for the raven toolchain.
//
//   raven ir|lean|quint ARGS...   tool subcommands
//   raven init [--check]          prepare a project (embedded support files)
//   raven verify [PATH...]        the formal work of a project; without raven.json the starter steps
//   raven self-link [DIR]         create the raven-ir / raven-lean / raven-quint aliases
//   raven-ir, raven-lean, raven-quint   the same binary invoked under an alias name
//
// No shell is involved anywhere: external tools (odin, lean, quint, cc, ...) are
// spawned with argument arrays and their exit codes are propagated unchanged.

import "core:fmt"
import "core:net"
import "core:mem/virtual"
import "core:os"
import "core:strings"

ROOT_USAGE :: `raven verify | quint --help | lean --help | ir --help
raven install [DIR]     copy this binary to DIR/raven (default bin) and link the aliases there
raven self-link [DIR]   create raven-ir, raven-lean, raven-quint next to the binary (or in DIR)
raven init [--check]    prepare a project: output storage and the quint-odin imports
raven init --build-script   also install the shared Raven bootstrap script
raven verify [--list] [--fresh] [--jobs N] [PATH...]   run the formal work of a project (see raven verify --help)
raven formal places|require    inventory external formal tools and check stored coverage
raven veil install [--check] | clean [--all]   manage the pinned Veil toolchain and cache
raven home [--create]   print the active output directory (follows the .raven link)
raven builds path       print the configured destination, which can differ from home
raven builds prepare    set up the output directory for this checkout
raven builds migrate    move existing output to the destination (stop writers first)
raven builds run -- PROGRAM [ARG...]   run one program with a private RAVEN_RUN_DIR
raven builds odin build|test PACKAGE   share compiled Odin programs
raven builds tests [--list | --run] [NAME...]   prepare, or run whole, shared test programs
raven home|builds path|prepare|migrate|unlink --project DIR   act on the checkout in DIR
raven lean audit-file|bindings-file ...   run one audit or binding generation on given files
raven builds --help     explain the builds actions and run lifecycle
raven skill [prompt]    print the embedded raven-builds SKILL.md for agents
raven version`

BUILDS_ACTIONS :: "expected raven builds path, prepare, migrate, unlink, run, odin or tests (see raven builds --help)"

BUILDS_USAGE :: `raven builds path                       print the configured destination
raven builds prepare                    set up the output directory for this checkout
raven builds migrate                    move existing output to the destination
raven builds unlink                     remove managed links and keep output
raven builds run -- PROGRAM [ARG...]    run PROGRAM with a private RAVEN_RUN_DIR
raven builds odin build|test PACKAGE    share compiled Odin programs
raven builds keep-self KEY             publish this Raven for the bootstrap script
raven builds tests [--list | --run] [NAME...]   prepare, or run whole, shared test programs
raven builds --help | help              print this help

raven home --create creates the active output directory if needed.
raven home prints the active output directory, which follows the .raven link.
raven builds path prints the configured destination, which can differ from it.
Capture both before changing HOME or the checkout, and check each lookup:

  output="$(raven home)" || exit 1
  target="$(raven builds path)" || exit 1

migrate moves existing output; stop every process writing to it first.
run waits for one managed foreground child. Raven removes its private
RAVEN_RUN_DIR when the child succeeds and keeps it, reporting the path, when
the child fails so that the output can be diagnosed. Everything after -- belongs
to the child, including a literal --help.
Run raven skill or raven skill prompt to print the embedded agent guide.`

BUILDS_RUN_USAGE :: `raven builds run -- PROGRAM [ARG...]

Raven prepares the output directory, creates a private RAVEN_RUN_DIR, runs
PROGRAM and waits for that one managed foreground child. The child receives
RAVEN_OUTPUT_DIR for durable output. Its streams and exit
status pass through unchanged. The directory is removed when the child
succeeds and retained, with its path reported, when the child fails.
Everything after -- belongs to the child, including a literal --help.`

VERSION :: "raven-cli 1"

ALIASES := [?]string{"raven-ir", "raven-lean", "raven-quint"}

// Maps an invocation name (argv[0] basename) to the tool it stands for.
alias_tool :: proc(name: string) -> (tool: string, ok: bool) {
	n := strings.trim_suffix(name, ".exe")
	if n == "raven-ir" {return "ir", true}
	if n == "raven-lean" {return "lean", true}
	if n == "raven-quint" {return "quint", true}
	return "", false
}

run_tool :: proc(tool: string, args: []string) -> int {
	switch tool {
	case "ir":
		return cmd_ir(args)
	case "lean":
		return cmd_lean(args)
	case "quint":
		return cmd_quint(args)
	}
	return EXIT_USAGE
}

// Quint starts an Apalache server even when TLC checks the model. Let the OS
// choose a local port per invocation, as in tests/_port_base_common.py. Release
// it immediately before handoff. A bind failure still fails verification.
checker_endpoint :: proc() -> (string, bool) {
	listener, err := net.listen_tcp({address = net.IP4_Loopback, port = 0})
	if err != nil {
		return "", false
	}
	defer net.close(listener)
	bound, info_err := net.bound_endpoint(listener)
	if info_err != nil || bound.port <= 0 {
		return "", false
	}
	return fmt.aprintf("localhost:%d", bound.port), true
}

// Creates the alias names next to the running binary: relative symlinks, or copies where
// symlinks are unavailable.
cmd_self_link :: proc(args: []string) -> int {
	exe, err := os.get_executable_path(context.allocator)
	if err != nil {
		return fail(EXIT_FAILURE, "cannot locate the running binary: %v", err)
	}
	dir := args[0] if len(args) > 0 else dirname(exe)
	resolved_dir, code := prepare_managed_directory(dir)
	if code != 0 {return code}
	dir = resolved_dir
	return link_aliases(dir, exe, args[0] if len(args) > 0 else dir)
}

// Bootstrap without a shell: copies the running binary to DIR/raven (default bin/) and
// links the aliases to that copy. `odin build` does not create its output directory, so
// the build task compiles next to the sources and lets the binary install itself.
cmd_install :: proc(args: []string) -> int {
	exe, err := os.get_executable_path(context.allocator)
	if err != nil {
		return fail(EXIT_FAILURE, "cannot locate the running binary: %v", err)
	}
	dir := args[0] if len(args) > 0 else "bin"
	resolved_dir, code := prepare_managed_directory(dir)
	if code != 0 {return code}
	display_dir := dir
	dir = resolved_dir
	if !mkdir_p(dir) {
		return fail(EXIT_FAILURE, "cannot create %s", args[0] if len(args) > 0 else "bin")
	}
	dest := join_path(dir, "raven")
	display_dest := join_path(display_dir, "raven")
	if absolute(dest) != exe {
		tmp := fmt.aprintf("%s.new.%d", dest, os.get_pid())
		defer os.remove(tmp)
		if copy_err := os.copy_file(tmp, exe); copy_err != nil {
			return fail(EXIT_FAILURE, "cannot write %s.new.%d: %v", display_dest, os.get_pid(), copy_err)
		}
		if chmod_err := os.chmod(tmp, {.Read_User, .Write_User, .Execute_User, .Read_Group, .Execute_Group, .Read_Other, .Execute_Other}); chmod_err != nil {
			return fail(EXIT_FAILURE, "cannot make %s.new.%d executable: %v", display_dest, os.get_pid(), chmod_err)
		}
		if rename_err := os.rename(tmp, dest); rename_err != nil {
			return fail(EXIT_FAILURE, "cannot publish %s: %v", display_dest, rename_err)
		}
	}
	return link_aliases(dir, absolute(dest), args[0] if len(args) > 0 else "bin")
}

// Resolve existing ancestors so aliases and missing descendants of either managed
// checkout slot are classified before an install or link writes anything.
valid_link_traversals :: proc(path: string, depth: int) -> bool {
	if depth > 40 {return false}
	for i in 1..=len(path) {
		if i < len(path) && path[i] != '/' {continue}
		prefix := path[:i]
		if target, err := os.read_link(prefix, context.allocator); err == nil {
			if !strings.has_prefix(target, "/") {target = join_path(dirname(prefix), target)}
			if !valid_link_traversals(target, depth + 1) {return false}
		}
	}
	for i in 0..<len(path) {
		if strings.has_prefix(path[i:], "/..") && (i + 3 == len(path) || path[i + 3] == '/') {
			if resolved, err := os.get_absolute_path(path[:i], context.allocator); err != nil || !os.is_directory(resolved) {return false}
		}
	}
	return true
}

// Find a broken reserved slot through aliases without resolving the broken link.
// Parent traversals must be checked by the ordinary operand validation first.
broken_managed_link :: proc(path, root: string, case_insensitive: bool, depth: int) -> bool {
	if depth > 40 {return false}
	for i in 0..<len(path) {
		if strings.has_prefix(path[i:], "/..") && (i + 3 == len(path) || path[i + 3] == '/') {
			if resolved, err := os.get_absolute_path(path[:i], context.allocator); err != nil || !os.is_directory(resolved) {return false}
		}
	}
	for i in 1..=len(path) {
		if i < len(path) && path[i] != '/' {continue}
		prefix := path[:i]
		target, err := os.read_link(prefix, context.allocator)
		if err != nil {continue}
		name := basename(prefix)
		if case_insensitive {name = strings.to_lower(name)}
		parent, parent_err := os.get_absolute_path(dirname(prefix), context.allocator)
		if (name == ".raven" || name == "_apalache-out") && parent_err == nil && parent == root && !os.is_directory(prefix) {return true}
		if !strings.has_prefix(target, "/") {target = join_path(dirname(prefix), target)}
		if broken_managed_link(fmt.tprintf("%s%s", target, path[i:]), root, case_insensitive, depth + 1) {return true}
		return false
	}
	return false
}

prepare_managed_directory :: proc(dir: string) -> (string, int) {
	if dir == "" {return dir, 0}
	root, root_err := os.get_absolute_path(".", context.allocator)
	if root_err != nil {return dir, EXIT_FAILURE}
	candidate := absolute(dir)
	original := trim_trailing_slashes(candidate)
	candidate = original
	case_insensitive := false
	probe := root
	for {
		probe_name := basename(probe)
		alternate := strings.to_upper(probe_name)
		if alternate == probe_name {alternate = strings.to_lower(probe_name)}
		if alternate != probe_name {
			alt_path, alt_err := os.get_absolute_path(join_path(dirname(probe), alternate), context.allocator)
			case_insensitive = alt_err == nil && alt_path == probe
			break
		}
		parent := dirname(probe)
		if parent == probe {break}
		probe = parent
	}
	link_count := 0
	dangling_link := false
	for {
		if broken_managed_link(candidate, root, case_insensitive, 0) {return dir, build_paths("prepare")}
		if !valid_link_traversals(candidate, 0) {return dir, fail(EXIT_FAILURE, "cannot create %s", dir)}
		// Inspect each prefix before a parent traversal before path normalization.
		for i in 0..<len(candidate) {
			if strings.has_prefix(candidate[i:], "/..") && (i + 3 == len(candidate) || candidate[i + 3] == '/') {
				prefix := candidate[:i]
				if resolved, err := os.get_absolute_path(prefix, context.allocator); err != nil || !os.is_directory(resolved) {
					return dir, fail(EXIT_FAILURE, "cannot create %s", dir)
				}
			}
		}
		// Inspect symlink targets before the platform resolver can normalize them.
		for i in 1..=len(candidate) {
			if i < len(candidate) && candidate[i] != '/' {continue}
			prefix := candidate[:i]
			if target, link_err := os.read_link(prefix, context.allocator); link_err == nil {
				if !strings.has_prefix(target, "/") {target = join_path(dirname(prefix), target)}
				for j in 0..<len(target) {
					if strings.has_prefix(target[j:], "/..") && (j + 3 == len(target) || target[j + 3] == '/') {
						if resolved, target_err := os.get_absolute_path(target[:j], context.allocator); target_err != nil || !os.is_directory(resolved) {
							return dir, fail(EXIT_FAILURE, "cannot create %s", dir)
						}
					}
				}
			}
		}
		resolved, err := os.get_absolute_path(candidate, context.allocator)
		if err == nil {
			if !os.is_directory(resolved) {
				slots := []string{".raven", "_apalache-out"}
				for slot in slots {
					slot_path := join_path(root, slot)
					if resolved == slot_path || (case_insensitive && strings.to_lower(resolved) == strings.to_lower(slot_path)) {return dir, build_paths("prepare")}
				}
				return dir, fail(EXIT_FAILURE, "cannot create %s", dir)
			}
			suffix := original[len(candidate):]
			joined := join_path(resolved, strings.trim_prefix(suffix, "/")) if suffix != "" else resolved
			full, clean_err := os.clean_path(joined, context.allocator)
			if clean_err != nil {return dir, EXIT_FAILURE}
			// Normalizing a missing segment followed by ".." can expose another
			// existing alias. Resolve the normalized path before classifying it.
			if full != joined {
				original = full
				candidate = full
				continue
			}
			slots := []string{".raven", "_apalache-out"}
			for slot in slots {
				slot_lexical := join_path(root, slot)
				compare_full := strings.to_lower(full) if case_insensitive else full
				compare_slot := strings.to_lower(slot_lexical) if case_insensitive else slot_lexical
				if compare_full == compare_slot || strings.has_prefix(compare_full, fmt.tprintf("%s/", compare_slot)) {
					code := build_paths("prepare")
					if code != 0 {return full, code}
					if dangling_link {return dir, fail(EXIT_FAILURE, "cannot create %s", dir)}
					return full, 0
				}
				if slot_path, slot_err := os.get_absolute_path(slot, context.allocator); slot_err == nil && (full == slot_path || (slot_path == "/" && strings.has_prefix(full, "/")) || strings.has_prefix(full, fmt.tprintf("%s/", slot_path))) {
					code := build_paths("prepare")
					if code != 0 {return full, code}
					if dangling_link {return dir, fail(EXIT_FAILURE, "cannot create %s", dir)}
					return full, 0
				}
			}
			if dangling_link {return dir, fail(EXIT_FAILURE, "cannot create %s", dir)}
			return full, 0
		}
		candidate_parent, parent_err := os.get_absolute_path(dirname(candidate), context.allocator)
		if parent_err == nil && candidate_parent == root {
			managed_slots := []string{".raven", "_apalache-out"}
			for slot in managed_slots {
				if basename(candidate) == slot || (case_insensitive && strings.to_lower(basename(candidate)) == slot) {
					return original, build_paths("prepare")
				}
			}
		}
		if target, link_err := os.read_link(candidate, context.allocator); link_err == nil {
			link_count += 1
			if link_count > 40 {return dir, fail(EXIT_FAILURE, "cannot create %s", dir)}
			suffix := original[len(candidate):]
			if !strings.has_prefix(target, "/") {target = join_path(dirname(candidate), target)}
			if _, target_err := os.get_absolute_path(target, context.allocator); target_err != nil {dangling_link = true}
			original = join_path(target, strings.trim_prefix(suffix, "/")) if suffix != "" else target
			candidate = original
			continue
		}
		parent := dirname(candidate)
		if parent == candidate {return dir, EXIT_FAILURE}
		candidate = parent
	}
}

link_aliases :: proc(dir, exe, display_dir: string) -> int {
	target := basename(exe)
	if !mkdir_p(dir) {
		return fail(EXIT_FAILURE, "cannot create %s", display_dir)
	}
	for alias in ALIASES {
		path := join_path(dir, alias)
		os.remove(path)
		link_target := target if absolute(dir) == dirname(exe) else exe
		if os.symlink(link_target, path) != nil {
			if copy_err := os.copy_file(path, exe); copy_err != nil {
				return fail(EXIT_FAILURE, "cannot create %s: %v", join_path(display_dir, alias), copy_err)
			}
		}
	}
	return 0
}

// Nothing, or "--project DIR" once with a non-empty directory.
project_option :: proc(args: []string) -> (project: string, ok: bool) {
	if len(args) == 0 {return ".", true}
	if len(args) != 2 || args[0] != "--project" || args[1] == "" {return "", false}
	return args[1], true
}

dispatch :: proc(argv: []string) -> int {
	if len(argv) == 0 {
		return EXIT_USAGE
	}
	if tool, ok := alias_tool(basename(argv[0])); ok {
		return run_tool(tool, argv[1:])
	}
	args := argv[1:]
	sub := args[0] if len(args) > 0 else "help"
	switch sub {
	case "", "help", "--help":
		fmt.println(ROOT_USAGE)
		return 0
	case "version", "--version":
		fmt.println(VERSION)
		return 0
	case "ir", "lean", "quint":
		return run_tool(sub, args[1:])
	case "skill":
		if len(args) == 2 && (args[1] == "--help" || args[1] == "help") {
			fmt.println("raven skill [prompt]   write the complete raven-builds SKILL.md to stdout")
			return 0
		}
		if len(args) > 2 || (len(args) == 2 && args[1] != "prompt") {
			return fail(EXIT_USAGE, "expected raven skill [prompt]")
		}
		fmt.print(#load("raven-builds.md", string))
		return 0
	case "home":
		project, create, valid := ".", false, true
		project_seen := false
		for i := 1; i < len(args) && valid; i += 1 {
			switch args[i] {
			case "--create":
				valid = !create
				create = true
			case "--project":
				valid = !project_seen && i + 1 < len(args) && args[i + 1] != "" && args[i + 1] != "--create" && args[i + 1] != "--project"
				if valid {i += 1; project = args[i]}
				project_seen = true
			case:
				valid = false
			}
		}
		if !valid {return fail(EXIT_USAGE, "expected raven home")}
		return build_paths("create" if create else "home", project)
	case "builds":
		if len(args) == 2 && (args[1] == "--help" || args[1] == "help") {
			fmt.println(BUILDS_USAGE)
			return 0
		}
		if len(args) >= 2 && args[1] == "run" {return cmd_builds_run(args[2:])}
		if len(args) >= 2 && args[1] == "odin" {return cmd_builds_odin(args[2:])}
		if len(args) >= 2 && args[1] == "keep-self" {return cmd_builds_keep_self(args[2:])}
		if len(args) >= 2 && args[1] == "tests" {return cmd_builds_tests(args[2:])}
		if len(args) < 2 {return fail(EXIT_USAGE, BUILDS_ACTIONS)}
		project, ok := project_option(args[2:])
		if !ok {return fail(EXIT_USAGE, BUILDS_ACTIONS)}
		switch args[1] {
		case "path", "prepare", "migrate", "home", "unlink":
			return build_paths(args[1], project)
		}
		return fail(EXIT_USAGE, BUILDS_ACTIONS)
	case "init":
		return cmd_init(args[1:])
	case "veil":
		return cmd_veil(args[1:])
	case "formal":
		return cmd_formal(args[1:])
	case "verify":
		return cmd_verify(args[1:])
	case "exec-limited":
		when ODIN_OS != .Windows {return cmd_exec_limited(args[1:])}
	case "self-link":
		return cmd_self_link(args[1:])
	case "install":
		return cmd_install(args[1:])
	}
	if tool, ok := alias_tool(sub); ok {
		return run_tool(tool, args[1:])
	}
	fmt.eprintln(ROOT_USAGE)
	return EXIT_USAGE
}

main :: proc() {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {out_of_memory()}
	// lifetime: arena is owned by main through the end of dispatch.
	command_arena = virtual.arena_allocator(&arena)
	// lifetime: faults lives in main's frame, which outlives every allocation.
	faults := Fatal_Allocator{backing = command_arena, countdown = fault_countdown()}
	context.allocator = fatal_allocator(&faults)
	code := dispatch(os.args)
	virtual.arena_destroy(&arena)
	os.exit(code)
}
