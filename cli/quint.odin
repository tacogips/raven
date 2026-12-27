package main

// raven-quint: typecheck, simulate and replay Quint specs, codegen, shrink, verify.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

QUINT_USAGE :: `raven-quint check|simulate|test [spec [invariant [traces [steps [seed]]]]]
raven-quint test [spec [invariant [traces [steps [seed]]]]] [--after-replay PROGRAM [ARG...]]
raven-quint replay TRACE...
raven-quint shrink TRACE NEW_FILE [--runner BIN]
raven-quint verify SPEC [quint verify options]
  Verification prepares build output links and rejects conflicting slots.
  No arguments, help, --help, and --version do not prepare output.
raven-quint codegen MANIFEST...        generate typed Odin decoders from the typechecked Quint IR
raven-quint check-codegen MANIFEST...  fail if generated files are stale or edited
RAVEN_RUNNER=<package dir> selects the replay runner package (default: replay)
Successful test traces are removed after replay by default.
Retained evidence is in the printed ITF directory.
RAVEN_QUINT_KEEP_ALL=1 retains successful test traces
RAVEN_TRACE_DIR provides the absolute trace directory to the after-replay program`

// Resolve only the helper. Manifest, trace, runner and output paths belong
// to the caller and must keep their original working directory.
quint_helper :: proc(name: string) -> (path: string, code: int) {
	local := join_path("quint-odin", name)
	if os.exists(local) {
		return local, 0
	}
	vendored := join_path("vendor/raven", local)
	if os.exists(vendored) {
		return vendored, 0
	}
	return support_path(local)
}

// Builds the runner package and runs the consumer synchronously. The default package keeps
// its Stage 1 output path .raven/replay. Any other package builds into a directory made by
// os.make_directory_temp, so concurrent invocations (even of the same package) never share
// an output path. The directory is removed when the last consumer has exited, on every path.
// `shrinking` runs quint-odin/shrink.py with RAVEN_RUNNER_BIN set; otherwise the binary is
// run directly with `args`.
run_with_runner :: proc(args: []string, shrinking: bool) -> int {
	pkg := os.get_env_alloc("RAVEN_RUNNER", context.allocator)
	if pkg == "" {
		pkg = "replay"
	}
	// Resolved before prepare: prepare creates .raven, which would make any directory look like
	// a prepared project root.
	shrink := ""
	if shrinking {
		helper, helper_code := quint_helper("shrink.py")
		if helper_code != 0 {return helper_code}
		shrink = helper
	}
	if code := build_paths("prepare"); code != 0 {return code}
	if !mkdir_p(".raven") {
		return fail(EXIT_FAILURE, "cannot create .raven")
	}
	bin: string
	if pkg == "replay" {
		bin = ".raven/replay"
	} else {
		dir, dir_err := os.make_directory_temp(".raven", "runner.", context.allocator)
		if dir_err != nil {
			return fail(EXIT_FAILURE, "cannot create a runner directory under .raven: %v", dir_err)
		}
		// Scope covers both the build and the consumer; removes exactly this directory.
		defer os.remove_all(dir)
		bin = join_path(dir, strings.concatenate({"runner_", basename(pkg)}))
		return build_and_consume(pkg, bin, args, shrink)
	}
	return build_and_consume(pkg, bin, args, shrink)
}

// shrink is the path of shrink.py, "" for a plain run.
build_and_consume :: proc(pkg, bin: string, args: []string, shrink: string) -> int {
	if code := run({"odin", "build", pkg, fmt.aprintf("-out:%s", bin)}); code != 0 {
		return code
	}
	argv := make([dynamic]string)
	if shrink != "" {
		append(&argv, "python", shrink)
		append(&argv, ..args)
		return run(argv[:], extra_env = {fmt.aprintf("RAVEN_RUNNER_BIN=%s", bin), "RAVEN_PREPARE_CALLBACK="})
	}
	append(&argv, bin)
	append(&argv, ..args)
	return run(argv[:])
}

quint_verify_args :: proc(args: []string, allocate: proc() -> (string, bool)) -> (result: [dynamic]string, ok: bool) {
	separator := len(args)
	passthrough := false
	for arg, i in args {
		if arg == "--" {
			separator = i
			break
		}
		if arg == "--server-endpoint" || arg == "--serverEndpoint" ||
		   strings.has_prefix(arg, "--server-endpoint=") || strings.has_prefix(arg, "--serverEndpoint=") ||
		   arg == "--help" || arg == "--version" {
			passthrough = true
		}
		value := ""
		has_value := false
		if strings.has_prefix(arg, "--backend=") {
			value = arg[len("--backend="):]
			has_value = true
		} else if arg == "--backend" && i+1 < len(args) && args[i+1] != "--" {
			value = args[i+1]
			has_value = true
		}
		if has_value && value != "tlc" && value != "apalache" {
			passthrough = true
		}
	}
	if separator == 0 || (separator == 1 && args[0] == "help") {
		passthrough = true
	}
	append(&result, "quint", "verify")
	append(&result, ..args[:separator])
	if !passthrough {
		endpoint, allocated := allocate()
		if !allocated {return result, false}
		append(&result, "--server-endpoint", endpoint)
	}
	append(&result, ..args[separator:])
	return result, true
}

cmd_quint :: proc(args: []string) -> int {
	cmd := args[0] if len(args) > 0 else "help"
	rest := args[1:] if len(args) > 0 else args
	consumer: []string
	if cmd == "test" {
		for arg, i in rest {
			if arg == "--after-replay" {
				if i > 5 || i + 1 >= len(rest) || rest[i + 1] == "" {
					return fail(EXIT_USAGE, "--after-replay requires a program after at most five operands")
				}
				consumer = rest[i + 1:]
				rest = rest[:i]
				break
			}
		}
	}
	// `${1:-default}`: a missing or empty argument selects the default.
	arg_or :: proc(rest: []string, i: int, def: string) -> string {
		return rest[i] if i < len(rest) && rest[i] != "" else def
	}
	spec := arg_or(rest, 0, "specs/counter.qnt")

	switch cmd {
	case "", "help", "--help":
		fmt.println(QUINT_USAGE)
		return 0
	case "check":
		return run({"quint", "typecheck", spec})
	case "verify":
		info := len(rest) == 0 || (len(rest) == 1 && (rest[0] == "help" || rest[0] == "--help" || rest[0] == "--version"))
		if !info {
			if code := build_paths("prepare"); code != 0 {return code}
		}
		argv, ok := quint_verify_args(rest, checker_endpoint)
		if !ok {
			return fail(EXIT_FAILURE, "cannot allocate a local Quint verification endpoint")
		}
		return run(argv[:])
	case "codegen", "check-codegen":
		if len(rest) == 0 {
			fmt.eprintln(QUINT_USAGE)
			return EXIT_USAGE
		}
		exe, err := os.get_executable_path(context.allocator)
		if err != nil {return EXIT_FAILURE}
		mode := "generate" if cmd == "codegen" else "check"
		codegen, codegen_code := quint_helper("codegen.py")
		if codegen_code != 0 {return codegen_code}
		for manifest in rest {
			if code := run({"python", codegen, mode, manifest}, extra_env = {fmt.aprintf("RAVEN_PREPARE_CALLBACK=%s", exe)}); code != 0 {
				return code
			}
		}
		return 0
	case "shrink":
		if len(rest) < 2 {
			fmt.eprintln(QUINT_USAGE)
			return EXIT_USAGE
		}
		shrink_usage :: "usage: shrink.py TRACE NEW_FILE [--runner BIN]"
		positionals := 0
		explicit := false
		runner := ""
		for i := 0; i < len(rest); i += 1 {
			if rest[i] == "--runner" {
				i += 1
				if i >= len(rest) {fmt.eprintln(shrink_usage); return EXIT_USAGE}
				runner = rest[i]
				explicit = true
			} else {
				positionals += 1
			}
		}
		if positionals != 2 || (explicit && runner == "") {
			fmt.eprintln(shrink_usage if explicit else QUINT_USAGE)
			return EXIT_USAGE
		}
		if explicit {
			exe, err := os.get_executable_path(context.allocator)
			if err != nil {return EXIT_FAILURE}
			helper, helper_code := quint_helper("shrink.py")
			if helper_code != 0 {return helper_code}
			argv := make([dynamic]string)
			append(&argv, "python", helper)
			append(&argv, ..rest)
			return run(argv[:], extra_env = {fmt.aprintf("RAVEN_PREPARE_CALLBACK=%s", exe)})
		}
		return run_with_runner(rest, true)
	case "replay":
		if len(rest) == 0 {
			fmt.eprintln(QUINT_USAGE)
			return EXIT_USAGE
		}
		return run_with_runner(rest, false)
	case "simulate", "test":
	case:
		fmt.eprintln(QUINT_USAGE)
		return EXIT_USAGE
	}

	invariant := arg_or(rest, 1, "safe")
	count_s := arg_or(rest, 2, "10")
	steps_s := arg_or(rest, 3, "30")
	seed := arg_or(rest, 4, "42")
	if !is_positive_int(count_s) || !is_positive_int(steps_s) {
		return fail(EXIT_USAGE, "traces and steps must be positive integers (got %q, %q)", count_s, steps_s)
	}
	// Preserve the existing CLI count and generator verdict. Overflow must
	// never authorize cleanup, even if the wrapped count matches the files.
	count := 0
	for c in transmute([]byte)count_s {
		count = count * 10 + int(c - '0')
	}

	if code := build_paths("prepare"); code != 0 {return code}
	if !mkdir_p(".raven") {
		return fail(EXIT_FAILURE, "cannot create .raven")
	}
	parent := ".raven"
	if cmd == "simulate" && os.get_env_alloc("RAVEN_QUINT_KEEP_ALL", context.allocator) != "1" {
		if managed := managed_run_root(); managed != "" {parent = managed}
	}
	dir, dir_err := os.make_directory_temp(parent, "traces.", context.allocator)
	if dir_err != nil {
		return fail(EXIT_FAILURE, "cannot create a trace directory under .raven: %v", dir_err)
	}
	cleanup := cmd == "test" && os.get_env_alloc("RAVEN_QUINT_KEEP_ALL", context.allocator) != "1"
	owner: Trace_Owner
	owned := false
	if cleanup || len(consumer) > 0 {
		if _, ok := strconv.parse_int(count_s, 10); ok {
			owner, owned = trace_owner(dir)
			if owned {
				entries, read_err := os.read_directory_by_path(owner.dir, -1, context.allocator)
				owned = read_err == nil && len(entries) == 0
			}
		}
	}

	display_dir := dir
	if parent != ".raven" {display_dir = join_path(join_path(".raven", basename(parent)), basename(dir))}
	fmt.printfln("ITF directory %s (seed %s)", display_dir, seed)
	code := run(
		{
			"quint",
			"run",
			spec,
			"--backend",
			"rust",
			"--invariant",
			invariant,
			"--max-samples",
			count_s,
			"--n-traces",
			count_s,
			"--max-steps",
			steps_s,
			"--seed",
			seed,
			"--out-itf",
			strings.concatenate({dir, "/{seq}.itf.json"}),
			"--verbosity",
			"1",
		},
	)
	if code != 0 {
		return code
	}
	infos, read_err := os.read_directory_by_path(dir, -1, context.allocator)
	if read_err != nil {
		return fail(EXIT_FAILURE, "cannot read %s: %v", dir, read_err)
	}
	files := make([dynamic]string)
	for info in infos {
		if strings.has_suffix(info.name, ".itf.json") {
			append(&files, fmt.aprintf("%s/%s", dir, info.name))
		}
	}
	if len(files) != count {
		fmt.eprintln("Incomplete trace set")
		return 1
	}
	if cmd != "test" {
		return 0
	}

	// Keep the runner's original paths even when output is on another volume.
	inventory: []os.File_Info
	ready := false
	if owned && trace_owner_matches(owner) {
		inventory, ready = trace_inventory(owner.dir, files[:])
	}
	code = run_with_runner(sorted(files[:]), false)
	if code == 0 && len(consumer) > 0 {
		if !ready || !trace_inventory_matches(owner, files[:], inventory) {
			return fail(EXIT_FAILURE, "Trace consumer skipped: %s", dir)
		}
		trace_dir := absolute(owner.dir)
		if !is_absolute(trace_dir) {
			return fail(EXIT_FAILURE, "cannot establish absolute trace directory: %s", dir)
		}
		code = run(consumer, extra_env = {fmt.aprintf("RAVEN_TRACE_DIR=%s", trace_dir)}, allow_tool_override = false)
	}
	if code == 0 && cleanup {
		if ready {
			cleanup_test_traces(owner, files[:], inventory)
		} else {
			fmt.eprintfln("Trace cleanup skipped: %s", dir)
		}
	}
	return code
}

Trace_Owner :: struct {
	dir: string,
	placement, parent, child: os.File_Info,
}

// Follow the accepted placement and retain identities to detect replacements.
trace_owner :: proc(dir: string) -> (Trace_Owner, bool) {
	placement, err := os.lstat(".raven", context.allocator)
	if err != nil || placement.inode == 0 || (placement.type != .Symlink && placement.type != .Directory) {
		return {}, false
	}
	root := ".raven"
	if placement.type == .Symlink {
		target, link_err := os.read_link(root, context.allocator)
		if link_err != nil || target == "" {return {}, false}
		root = target
	}
	parent, parent_err := os.stat(root, context.allocator)
	if parent_err != nil || parent.type != .Directory || parent.inode == 0 {
		return {}, false
	}

	name := basename(dir)
	if !strings.has_prefix(name, "traces.") || dirname(dir) != ".raven" {
		return {}, false
	}
	path := join_path(root, name)
	child, child_err := os.lstat(path, context.allocator)
	if child_err != nil || child.type != .Directory || child.inode == 0 {
		return {}, false
	}
	return Trace_Owner{path, placement, parent, child}, true
}

same_trace_node :: proc(a, b: os.File_Info) -> bool {
	return a.device == b.device && a.inode == b.inode && a.type == b.type
}

trace_owner_matches :: proc(owner: Trace_Owner) -> bool {
	current, ok := trace_owner(join_path(".raven", basename(owner.dir)))
	return ok && current.dir == owner.dir &&
	       same_trace_node(current.placement, owner.placement) &&
	       same_trace_node(current.parent, owner.parent) &&
	       same_trace_node(current.child, owner.child)
}

// Require exactly the generated sequence. Index by number so sorting the
// replay argv never changes the order of the snapshots. Both scans are O(n).
trace_inventory :: proc(dir: string, files: []string) -> ([]os.File_Info, bool) {
	entries, err := os.read_directory_by_path(dir, -1, context.allocator)
	if err != nil || len(files) == 0 || len(entries) != len(files) {
		return nil, false
	}
	inventory := make([]os.File_Info, len(files))
	for file in files {
		name := basename(file)
		i, ok := strconv.parse_int(strings.trim_suffix(name, ".itf.json"), 10)
		if !ok || i < 0 || i >= len(files) || inventory[i].inode != 0 ||
		   name != fmt.tprintf("%d.itf.json", i) {
			return nil, false
		}
		info, stat_err := os.lstat(join_path(dir, name), context.allocator)
		if stat_err != nil || info.type != .Regular || info.inode == 0 {
			return nil, false
		}
		inventory[i] = info
	}
	return inventory, true
}

trace_inventory_matches :: proc(owner: Trace_Owner, files: []string, before: []os.File_Info) -> bool {
	if !trace_owner_matches(owner) {return false}
	after, ok := trace_inventory(owner.dir, files)
	if !ok || len(before) != len(after) {return false}
	for item, i in after {
		old := before[i]
		if !same_trace_node(item, old) || item.size != old.size || item.modification_time != old.modification_time {return false}
	}
	return true
}

cleanup_test_traces :: proc(owner: Trace_Owner, files: []string, before: []os.File_Info) {
	if !trace_inventory_matches(owner, files, before) {
		fmt.eprintfln("Trace cleanup skipped: %s", owner.dir)
		return
	}
	for info in before {
		if os.remove(info.fullpath) != nil {
			fmt.eprintfln("Trace cleanup incomplete: %s", owner.dir)
			return
		}
	}
	if os.remove(owner.dir) != nil {
		fmt.eprintfln("Trace cleanup incomplete: %s", owner.dir)
	}
}
