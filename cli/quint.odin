package main

// raven-quint: typecheck, simulate and replay Quint specs, codegen, shrink, verify.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "../formal"

QUINT_USAGE :: `raven-quint check [spec]
raven-quint simulate [spec [invariant [traces [steps [seed]]]]] [--after-simulate PROGRAM [ARG...]]
raven-quint test [spec [invariant [traces [steps [seed]]]]] [--after-replay PROGRAM [ARG...]]
raven-quint replay TRACE...
raven-quint shrink TRACE NEW_FILE [--runner BIN]
raven-quint verify SPEC --invariant NAME
  Veil by default. Options besides --main, --init, --step, --invariant,
  --invariants and --max-steps require --backend. --max-steps selects Apalache.
raven-quint refute SPEC NAME [NAME ...] [--main M] [--init A] [--step A] [--seed N] [--sim-samples N] [--sim-steps N]
  Use raven veil install to prepare Veil. Exit 3 means no verdict.
  Verification prepares the output directory and checks the .raven slot.
  No arguments, help, --help, and --version do not prepare output.
raven-quint codegen MANIFEST...        generate typed Odin decoders from the typechecked Quint IR
raven-quint check-codegen MANIFEST...  fail if generated files are stale or edited
raven-quint codegen --all [PATH...]    renew the files of every manifest of the project
RAVEN_RUNNER=<package dir> selects the replay runner package (default: replay)
Successful test traces are removed after replay by default.
Retained evidence is in the printed ITF directory.
RAVEN_QUINT_KEEP_ALL=1 retains successful test traces
RAVEN_TRACE_DIR provides the absolute trace directory to the after-simulate or after-replay program`

// Builds the runner package and runs the consumer synchronously. The default package keeps
// the shared replay output name. Any other package builds into a directory made by
// os.make_directory_temp, so concurrent invocations (even of the same package) never share
// an output path. The directory is removed when the last consumer has exited, on every path.
// `shrinking` shrinks with RAVEN_RUNNER_BIN set; otherwise the binary is run directly with
// `args`.
run_with_runner :: proc(args: []string, shrinking: bool) -> int {
	spans: Trace_Spans
	if shrinking {
		input, code := shrink_input(args[0])
		if code != 0 {return code}
		spans = input
		if link_code := link_for_operands(args[1]); link_code != 0 {return link_code}
	}
	pkg := os.get_env_alloc("RAVEN_RUNNER", context.allocator)
	if pkg == "" {
		pkg = "replay"
	}
	out, setup_code := use_output()
	if setup_code != 0 {return setup_code}
	bin: string
	if pkg == "replay" {
		bin = join_path(out.dir, "replay")
	} else {
		dir, dir_err := os.make_directory_temp(out.dir, "runner.", context.allocator)
		if dir_err != nil {
			return fail(EXIT_FAILURE, "cannot create a runner directory under %s: %v", shown_path(out, out.dir), dir_err)
		}
		// Scope covers both the build and the consumer; removes exactly this directory.
		defer os.remove_all(dir)
		bin = join_path(dir, strings.concatenate({"runner_", basename(pkg)}))
		return build_and_consume(pkg, bin, args, shrinking, spans)
	}
	return build_and_consume(pkg, bin, args, shrinking, spans)
}

build_and_consume :: proc(pkg, bin: string, args: []string, shrinking: bool, spans: Trace_Spans) -> int {
	if code := run({"odin", "build", pkg, fmt.aprintf("-out:%s", bin)}); code != 0 {
		return code
	}
	if shrinking {
		// The runner of a shrink sees which binary it is.
		if err := os.set_env("RAVEN_RUNNER_BIN", bin); err != nil {
			return fail(EXIT_FAILURE, "cannot set RAVEN_RUNNER_BIN: %v", err)
		}
		return shrink_with_runner(spans, args[1], bin)
	}
	argv := make([dynamic]string)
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

@(private = "file")
quint_check_choices :: proc(spec, main, step, found: string) -> int {
	if spec == "" || main == "" || step == "" || found == "" {
		return fail(EXIT_USAGE, "quint check requires a specification, main, step and report path")
	}
	compiled := join_path(dirname(found), "typecheck.json")
	if os.exists(compiled) && os.remove(compiled) != nil {
		fmt.eprintln("choice analysis unavailable: cannot clear typecheck output")
		return run({"quint", "typecheck", spec})
	}
	if os.exists(found) && os.remove(found) != nil {
		return fail(EXIT_FAILURE, "cannot clear choice report %s", found)
	}
	defer if os.exists(compiled) && os.remove(compiled) != nil {
		fmt.eprintln("choice analysis: cannot remove typecheck output")
	}
	null_path :: "NUL" when ODIN_OS == .Windows else "/dev/null"
	null, err := os.open(null_path, {.Write})
	if err != nil {return run({"quint", "typecheck", spec})}
	// lifetime: this call owns null until the typecheck child has been reaped.
	code := run({"quint", "typecheck", spec, "--out", compiled}, stdout = null, stderr = null)
	if os.close(null) != nil {fmt.eprintln("choice analysis: cannot close null output")}
	if code != 0 {return run({"quint", "typecheck", spec})}
	text, ok := read_text(compiled)
	if !ok {
		fmt.eprintln("choice analysis unavailable: step choice product is unknown (cannot read Quint typecheck output)")
		return 0
	}
	cutoff := formal.RETRIED_BELOW
	valid_cutoff := true
	if value, exists := os.lookup_env_alloc("QUINT_RETRY_NONDET_SMALLER_THAN", context.allocator); exists {
		cutoff, valid_cutoff = strconv.parse_u64(value, 10)
	}
	choices := formal.Choices{product = 1, open = true}
	if valid_cutoff {
		analyzed, problem := formal.step_choices(text, main, step, cutoff)
		if problem == "" {choices = analyzed} else {
			fmt.eprintfln("choice analysis unavailable: %s", problem)
		}
	}
	if choices.open || choices.product > 1 || choices.guard.product > 1 {
		report := formal.choices_text(choices)
		if report == "" || os.write_entire_file(found, transmute([]byte)report) != nil {
			fmt.eprintln("choice analysis unavailable: cannot write report")
		}
	}
	return 0
}

cmd_quint :: proc(args: []string) -> int {
	cmd := args[0] if len(args) > 0 else "help"
	rest := args[1:] if len(args) > 0 else args
	consumer: []string
	if cmd == "test" || cmd == "simulate" {
		marker := "--after-replay" if cmd == "test" else "--after-simulate"
		for arg, i in rest {
			if arg == marker {
				if i > 5 || i + 1 >= len(rest) || rest[i + 1] == "" {
					return fail(EXIT_USAGE, "%s requires a program after at most five operands", marker)
				}
				consumer = rest[i + 1:]
				rest = rest[:i]
				break
			}
		}
	}
	switch cmd {
	case "", "help", "--help":
		fmt.println(QUINT_USAGE)
		return 0
	case "check":
		if len(rest) == 9 && rest[1] == "--main" && rest[3] == "--init" && rest[5] == "--step" && rest[7] == "--found" {
			if rest[4] == "" {return fail(EXIT_USAGE, "quint check requires an init action")}
			return quint_check_choices(rest[0], rest[2], rest[6], rest[8])
		}
		if len(rest) > 1 {return fail(EXIT_USAGE, "quint check accepts at most one specification")}
		return run({"quint", "typecheck", quint_operand(rest, 0, "specs/counter.qnt")})
	case "verify":
		return cmd_quint_verify(rest)
	case "refute":
		return cmd_refute(rest)
	case "codegen", "check-codegen":
		if cmd == "codegen" && len(rest) > 0 && rest[0] == "--all" {
			return cmd_renew(.Codegen, false, rest[1:])
		}
		return quint_codegen_command(cmd == "check-codegen", rest)
	case "shrink":
		return quint_shrink_command(rest)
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
	return quint_traces_command(cmd, rest, consumer)
}

// `${1:-default}`: a missing or empty argument selects the default.
quint_operand :: proc(args: []string, i: int, fallback: string) -> string {
	return args[i] if i < len(args) && args[i] != "" else fallback
}

quint_codegen_command :: proc(check: bool, manifests: []string) -> int {
	if len(manifests) == 0 {
		fmt.eprintln(QUINT_USAGE)
		return EXIT_USAGE
	}
	mode := "generate" if !check else "check"
	os.unset_env("RAVEN_PREPARE_CALLBACK")
	for manifest in manifests {
		if code := cmd_codegen(mode, manifest); code != 0 {
			return code
		}
	}
	return 0
}

quint_shrink_command :: proc(args: []string) -> int {
	if len(args) < 2 {
		fmt.eprintln(QUINT_USAGE)
		return EXIT_USAGE
	}
	shrink_usage :: "usage: shrink.py TRACE NEW_FILE [--runner BIN]"
	positionals := 0
	explicit := false
	runner := ""
	for i := 0; i < len(args); i += 1 {
		if args[i] == "--runner" {
			i += 1
			if i >= len(args) {fmt.eprintln(shrink_usage); return EXIT_USAGE}
			runner = args[i]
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
		operands := make([dynamic]string)
		for i := 0; i < len(args); i += 1 {
			if args[i] == "--runner" {i += 1} else {append(&operands, args[i])}
		}
		return cmd_shrink(operands[0], operands[1], runner)
	}
	return run_with_runner(args, true)
}

// The command arena owns the returned file names and array.
trace_files :: proc(dir: string) -> ([dynamic]string, int) {
	infos, read_err := os.read_directory_by_path(dir, -1, context.allocator)
	if read_err != nil {
		return nil, fail(EXIT_FAILURE, "cannot read %s: %v", dir, read_err)
	}
	files := make([dynamic]string)
	for info in infos {
		if strings.has_suffix(info.name, ".itf.json") {
			append(&files, fmt.aprintf("%s/%s", dir, info.name))
		}
	}
	return files, 0
}

quint_traces_command :: proc(cmd: string, args, consumer: []string) -> int {
	spec := quint_operand(args, 0, "specs/counter.qnt")
	invariant := quint_operand(args, 1, "safe")
	count_s := quint_operand(args, 2, "10")
	steps_s := quint_operand(args, 3, "30")
	seed := quint_operand(args, 4, "42")
	if !is_positive_int(count_s) || !is_positive_int(steps_s) {
		return fail(EXIT_USAGE, "traces and steps must be positive integers (got %q, %q)", count_s, steps_s)
	}
	// Preserve the existing CLI count and generator verdict. Overflow must
	// never authorize cleanup, even if the wrapped count matches the files.
	count := 0
	for c in transmute([]byte)count_s {
		count = count * 10 + int(c - '0')
	}

	out, setup_code := use_output()
	if setup_code != 0 {return setup_code}
	parent := out.dir
	if cmd == "simulate" && os.get_env_alloc("RAVEN_QUINT_KEEP_ALL", context.allocator) != "1" {
		if managed := managed_run_root(); managed != "" {parent = managed}
	}
	dir, dir_err := os.make_directory_temp(parent, "traces.", context.allocator)
	if dir_err != nil {
		return fail(EXIT_FAILURE, "cannot create a trace directory under %s: %v", shown_path(out, out.dir), dir_err)
	}
	cleanup := cmd == "test" && os.get_env_alloc("RAVEN_QUINT_KEEP_ALL", context.allocator) != "1"
	owner: Trace_Owner
	owned := false
	if cleanup || len(consumer) > 0 {
		if _, ok := strconv.parse_int(count_s, 10); ok {
			owner, owned = trace_owner(out, dir)
			if owned {
				entries, read_err := os.read_directory_by_path(owner.dir, -1, context.allocator)
				owned = read_err == nil && len(entries) == 0
			}
		}
	}

	fmt.printfln("ITF directory %s (seed %s)", shown_path(out, dir), seed)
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
	files, files_code := trace_files(dir)
	if files_code != 0 {return files_code}
	if len(files) != count {
		fmt.eprintln("Incomplete trace set")
		return 1
	}
	if cmd == "simulate" && len(consumer) == 0 {
		return 0
	}

	inventory: []os.File_Info
	ready := false
	if owned && trace_owner_matches(owner) {
		inventory, ready = trace_inventory(owner.dir, files[:])
	}
	if cmd == "test" {
		// Keep the runner's original paths even when output is on another volume.
		code = run_with_runner(sorted(files[:]), false)
	}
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
	output: Output,
	dir: string,
	placement, root, managed, child: os.File_Info,
}

// Retain identities to detect replacements before releasing a trace directory.
trace_owner :: proc(out: Output, dir: string) -> (Trace_Owner, bool) {
	placement: os.File_Info
	if out.linked {
		info, err := os.lstat(".raven", context.allocator)
		if err != nil || info.inode == 0 || u64(info.inode) != out.slot.inode ||
		   u64(info.device) != out.slot.dev || (info.type != .Symlink && info.type != .Directory) {
			return {}, false
		}
		placement = info
	}
	root, root_err := os.lstat(out.dir, context.allocator)
	if root_err != nil || root.type != .Directory || root.inode == 0 {
		return {}, false
	}
	if !strings.has_prefix(basename(dir), "traces.") {return {}, false}
	// The caller creates traces under the output root or the verified managed run.
	parent := dirname(dir)
	managed: os.File_Info
	if parent != out.dir {
		if dirname(parent) != out.dir || !is_run_name(basename(parent)) {return {}, false}
		info, err := os.lstat(parent, context.allocator)
		if err != nil || info.type != .Directory || info.inode == 0 {return {}, false}
		managed = info
	}
	child, child_err := os.lstat(dir, context.allocator)
	if child_err != nil || child.type != .Directory || child.inode == 0 {return {}, false}
	return Trace_Owner{out, dir, placement, root, managed, child}, true
}

same_trace_node :: proc(a, b: os.File_Info) -> bool {
	return a.device == b.device && a.inode == b.inode && a.type == b.type
}

trace_owner_matches :: proc(owner: Trace_Owner) -> bool {
	current, ok := trace_owner(owner.output, owner.dir)
	return ok && current.dir == owner.dir &&
	       same_trace_node(current.placement, owner.placement) &&
	       same_trace_node(current.root, owner.root) &&
	       same_trace_node(current.managed, owner.managed) &&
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
