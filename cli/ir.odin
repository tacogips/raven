package main

// raven-ir: builds the IR worker (ir/cmd) under .raven when its sources changed, runs the
// real `odin check` as the first gate, then hands the arguments to the worker.

import irargs "../ir/args"
import "core:fmt"
import "core:os"
import "core:strings"

IR_USAGE :: `usage: raven-ir check|dump|obligations|bounds|extract-quint|check-quint|quint-vectors|extract-lean|check-lean|lean-vectors [options] PATH...
  check PATH...        real 'odin check' first, then the verification-fragment check
  dump PATH            canonical JSON IR
  obligations          explicit overflow / partial-operation obligations
  bounds PATH          loops / recursion without an explicit finite bound
  extract-quint PATH   executable Quint (stdout, or -o FILE)
  check-quint PATH FILE  fail unless FILE is the current extraction of PATH
  extract-quint --all [PATH...], extract-lean --all [PATH...]   renew every checked-in extraction
  quint-vectors PATH -o FILE  Quint tests with the IR evaluator's results as expectations
  extract-lean PATH    standalone Lean 4 definitions (stdout, or -o FILE)
  check-lean PATH FILE   fail unless FILE is the current Lean extraction of PATH
  lean-vectors PATH -o FILE   Lean #guards with the IR evaluator's results as expectations
  --native PREFIX --native-import PATH  also emit a native driver and expectations for advanced vectors
  --allow-odin NAME=DIR  authorize a pure source collection (repeatable)
  --contract-root NAME=DIR  authorize exact contracted imports (repeatable)
  --contracts FILE  declare advanced library contracts
  --workspace-root DIR   set the boundary for advanced directory imports
  --quint-bound PROC=K   give an explicit loop or recursion bound for Quint
  build-worker [--force]   (re)build .raven/raven-ir if its sources changed
Every command accepts --fragment=core|advanced (default core). The advanced fragment imports
raven:spec; the real compiler check then gets -collection:raven=$RAVEN_SPEC_ROOT
(default tests/parity_native) and any extra flags in $RAVEN_ODIN_FLAGS.
RAVEN_IR_NO_ODIN_CHECK=1 skips the real-compiler check.`

IR_ATTRIBUTE :: "-custom-attribute:raven_checked,raven_wrap"
IR_WORKER :: "raven-ir"
IR_STAMP :: "raven-ir.stamp"
IR_BUILD_FLAGS :: "-o:minimal"

ir_commands := [?]string {
	"check",
	"dump",
	"obligations",
	"bounds",
	"extract-quint",
	"check-quint",
	"quint-vectors",
	"extract-lean",
	"check-lean",
	"lean-vectors",
}

ir_is_command :: proc(cmd: string) -> bool {
	for c in ir_commands {
		if c == cmd {
			return true
		}
	}
	return false
}

ir_read_source :: proc(path: string) -> (string, bool) {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux {
		f, err := os.open(path, {.Read, .Non_Blocking})
		if err != nil { return "", false }
		defer os.close(f)
		info, stat_err := os.fstat(f, context.allocator)
		if stat_err != nil { return "", false }
		defer os.file_info_delete(info, context.allocator)
		if info.type != .Regular { return "", false }
		data, read_err := os.read_entire_file_from_file(f, context.allocator)
		if read_err != nil { return "", false }
		return string(data), true
	} else {
		return read_text(path)
	}
}

// Fingerprint of the sources the worker depends on: the build flags and the path and
// content of every .odin file below ir/ except the independent adv_tests package.
// Content (not mtimes) decides, so copies, checkouts
// and `touch` neither cause nor hide rebuilds.
ir_source_fingerprint :: proc(root: string) -> (fp: string, ok: bool) {
	h := fnv_new()
	fnv_string(&h, IR_BUILD_FLAGS)
	fnv_string(&h, IR_ATTRIBUTE)
	files := make([dynamic]string)
	if !walk_files(root, ".odin", &files, include_file_links = true, skip_dir = "adv_tests") {
		return "", false
	}
	for rel in sorted(files[:]) {
		text, read_ok := ir_read_source(join_path(root, rel))
		if !read_ok {
			return "", false
		}
		fnv_string(&h, rel)
		fnv_string(&h, text)
	}
	return fmt.aprintf("%016x", h.h), true
}

// The directory of the worker sources: the project's ir/ when it holds them, else the ir/
// of the tool tree. Called before any prepare of the command.
ir_root :: proc() -> (root: string, code: int) {
	if os.is_directory("ir/cmd") {return "ir", 0}
	cmd := ""
	cmd, code = support_path("ir/cmd")
	if code != 0 {return "", code}
	return dirname(cmd), 0
}

// Fingerprint of the compiler version; `code` is the exit status of `odin version`
// (127 when odin is not installed).
ir_odin_fingerprint :: proc() -> (fp: string, code: int) {
	version, c := run_capture({"odin", "version"})
	if c != 0 {
		return "", c
	}
	h := fnv_new()
	fnv_string(&h, strings.trim_space(version))
	return fmt.aprintf("%016x", h.h), 0
}

// "size:hash" of the worker binary on disk, "" when it is missing, empty or unreadable.
// The stamp records it so a worker replaced behind the stamp's back is noticed.
ir_binary_digest :: proc(worker: string) -> string {
	data, err := os.read_entire_file(worker, context.allocator)
	if err != nil || len(data) == 0 {
		return ""
	}
	h := fnv_new()
	fnv_bytes(&h, data)
	return fmt.aprintf("%d:%016x", len(data), h.h)
}

Ir_Stamp :: struct {
	src, odin, bin: string,
}

ir_stamp_text :: proc(s: Ir_Stamp) -> string {
	return fmt.aprintf("src=%s\nodin=%s\nbin=%s\n", s.src, s.odin, s.bin)
}

ir_parse_stamp :: proc(text: string) -> (s: Ir_Stamp, ok: bool) {
	for line in strings.split_lines(text) {
		switch {
		case strings.has_prefix(line, "src="):
			s.src = strings.trim_space(line[4:])
		case strings.has_prefix(line, "odin="):
			s.odin = strings.trim_space(line[5:])
		case strings.has_prefix(line, "bin="):
			s.bin = strings.trim_space(line[4:])
		}
	}
	return s, s.src != "" && s.odin != "" && s.bin != ""
}

// Builds .raven/raven-ir unless it is executable and its stamp matches the sources, the
// compiler and the binary itself. Without a usable `odin` a worker whose sources and binary
// match is still accepted (nothing needs compiling); otherwise the status is 127 (missing
// compiler). The binary and the stamp are published with rename, so an interrupted or
// concurrent build never leaves a half-written worker that looks fresh.
ensure_ir_worker :: proc(force: bool, root: string) -> (worker: string, code: int) {
	x: Attempt
	selected, found := find_output(&x, ".")
	if !found {return "", output_setup_failed(x.err)}
	worker = join_path(selected.dir, IR_WORKER)
	stamp_path := join_path(selected.dir, IR_STAMP)
	src, src_ok := ir_source_fingerprint(root)
	if !src_ok {
		return "", fail(EXIT_FAILURE, "cannot fingerprint ir/")
	}
	odin_fp, odin_code := ir_odin_fingerprint()
	if !force && is_executable_file(worker) {
		if text, ok := read_text(stamp_path); ok {
			if stamp, parsed := ir_parse_stamp(text); parsed && stamp.src == src {
				bin := ir_binary_digest(worker)
				if bin != "" && stamp.bin == bin && (odin_code != 0 || stamp.odin == odin_fp) {
					return worker, 0
				}
			}
		}
	}
	if odin_code != 0 {
		return "", fail(
			EXIT_NOT_FOUND if odin_code == EXIT_NOT_FOUND else EXIT_FAILURE,
			"the IR worker must be built but `odin version` failed (is `odin` on PATH?)",
		)
	}
	out, setup_code := use_output()
	if setup_code != 0 {return "", setup_code}
	worker = join_path(out.dir, IR_WORKER)
	stamp_path = join_path(out.dir, IR_STAMP)
	tmp := fmt.aprintf("%s.new.%d", worker, os.get_pid())
	defer os.remove(tmp)
	apple: Apple_Tools
	extra: []string
	if apple_tools(&apple, context.allocator) {
		env, alloc_err := apple_env(apple, context.allocator)
		if alloc_err == nil {extra = env}
	}
	code = run({"odin", "build", strings.concatenate({root, "/cmd"}), fmt.aprintf("-out:%s", tmp), IR_BUILD_FLAGS, IR_ATTRIBUTE}, extra_env = extra)
	if code != 0 {
		return "", code
	}
	if err := os.rename(tmp, worker); err != nil {
		return "", fail(EXIT_FAILURE, "cannot publish %s: %v", worker, err)
	}
	stamp := Ir_Stamp{src, odin_fp, ir_binary_digest(worker)}
	if stamp.bin == "" {
		return "", fail(EXIT_FAILURE, "%s is missing or empty after the build", worker)
	}
	stamp_tmp := fmt.aprintf("%s.new.%d", stamp_path, os.get_pid())
	defer os.remove(stamp_tmp)
	if err := os.write_entire_file(stamp_tmp, transmute([]byte)ir_stamp_text(stamp)); err != nil {
		return "", fail(EXIT_FAILURE, "cannot write %s: %v", stamp_tmp, err)
	}
	if err := os.rename(stamp_tmp, stamp_path); err != nil {
		return "", fail(EXIT_FAILURE, "cannot publish %s: %v", stamp_path, err)
	}
	return worker, 0
}

// The Odin source operands of `args` (the arguments after the command): option values
// (-o FILE, --module NAME, ...) and options are not sources, and neither is the .qnt/.lean
// operand that ends a check-quint / check-lean invocation.
ir_check_operands :: proc(cmd: string, parsed: irargs.Options) -> []string {
 paths := parsed.paths[:]
 if cmd == "check-quint" || cmd == "check-lean" {return paths[:len(paths)-1]}
 return paths
}

// The raven: collection root of the advanced fragment: RAVEN_SPEC_ROOT, else the project's
// tests/parity_native, else the one of the tool tree.
ir_spec_root :: proc() -> (root: string, code: int) {
 root = os.get_env_alloc("RAVEN_SPEC_ROOT", context.allocator)
 if root != "" {return root, 0}
 spec := ""
 spec, code = support_path("tests/parity_native/spec")
 if code != 0 {return "", code}
 return dirname(spec), 0
}

ir_collection_flags :: proc(spec_root: string) -> []string {
 flags := make([dynamic]string)
 if spec_root != "" {
  append(&flags, fmt.aprintf("-collection:raven=%s", spec_root))
 }
 append(&flags, ..split_flags(os.get_env_alloc("RAVEN_ODIN_FLAGS", context.allocator)))
 return flags[:]
}

ir_prepare_destination :: proc(path: string) -> int {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux {
		return ir_prepare_linked_output(path)
	} else {
		destination := dirname(path) if path_lexists(path) && !os.is_directory(path) else path
		_, code := prepare_managed_directory(destination)
		return code
	}
}

cmd_ir :: proc(args: []string) -> int {
	cmd := args[0] if len(args) > 0 else "help"
	switch {
	case cmd == "" || cmd == "help" || cmd == "--help":
		fmt.println(IR_USAGE)
		return 0
	case cmd == "build-worker":
		force := len(args) > 1 && args[1] == "--force"
		if len(args) > 1 && !force {
			fmt.eprintln(IR_USAGE)
			return EXIT_USAGE
		}
		if len(args) > 2 {return EXIT_USAGE}
		root, root_code := ir_root()
		if root_code != 0 {return root_code}
		_, code := ensure_ir_worker(force, root)
		return code
	case !ir_is_command(cmd):
		fmt.eprintln(IR_USAGE)
		return EXIT_USAGE
	}

	if (cmd == "extract-quint" || cmd == "extract-lean") && len(args) > 1 && args[1] == "--all" {
		return cmd_renew(.Extraction, cmd == "extract-lean", args[2:])
	}

	parsed, diagnostic := irargs.parse(cmd, args[1:])
	if diagnostic != "" {fmt.eprintln(diagnostic); return EXIT_USAGE}
	policy_flags, policy_code := ir_policy_flags(cmd, parsed)
	if policy_code != 0 {return policy_code}
	if parsed.contracts != "" && parsed.native_prefix != "" {
		return fail(EXIT_USAGE, "--native cannot sample a contract graph")
	}
	if parsed.advanced && apple_names_target(ir_collection_flags("")) {
		return fail(EXIT_USAGE, "advanced extraction requires the native target; remove target overrides from RAVEN_ODIN_FLAGS")
	}
	writes := parsed.output != "" && (cmd == "extract-quint" || cmd == "extract-lean" || cmd == "quint-vectors" || cmd == "lean-vectors")
	if writes {
		x: Attempt
		if _, ok := check_output(&x, "."); !ok {return output_setup_failed(x.err)}
	}
	// Locate the project before preparing its output.
	root, root_code := ir_root()
	if root_code != 0 {return root_code}
	spec_root := ""
	if parsed.advanced && os.get_env_alloc("RAVEN_IR_NO_ODIN_CHECK", context.allocator) != "1" {
		resolved, spec_code := ir_spec_root()
		if spec_code != 0 {return spec_code}
		spec_root = resolved
	}
	if writes {
		if code := ir_prepare_destination(parsed.output); code != 0 {return code}
		if parsed.native_prefix != "" {
			for suffix in ([]string{".odin", ".expected"}) {
				if code := ir_prepare_destination(strings.concatenate({parsed.native_prefix, suffix})); code != 0 {return code}
			}
		}
	}
	worker, worker_code := ensure_ir_worker(false, root)
	if worker_code != 0 {return worker_code}

	// The Odin compiler is the first gate: the source must be a valid Odin package.
	if os.get_env_alloc("RAVEN_IR_NO_ODIN_CHECK", context.allocator) != "1" {
		extra := ir_collection_flags(spec_root)
		operands := ir_check_operands(cmd, parsed)
		for operand in operands {
			argv := make([dynamic]string)
			append(&argv, "odin", "check", operand)
			if !os.is_directory(operand) {
				append(&argv, "-file")
			}
			append(&argv, "-no-entry-point")
			append(&argv, ..extra)
			append(&argv, ..policy_flags[:])
			append(&argv, IR_ATTRIBUTE + ",raven_thread" if parsed.advanced else IR_ATTRIBUTE)
			if code := run(argv[:]); code != 0 {
				return code
			}
		}
	}

	argv := make([dynamic]string)
	append(&argv, worker)
	append(&argv, ..args)
	return run(argv[:])
}
