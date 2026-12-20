package main

// raven-ir: builds the IR worker (ir/cmd) under .raven when its sources changed, runs the
// real `odin check` as the first gate, then hands the arguments to the worker.

import irargs "../ir/args"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:strconv"

IR_USAGE :: `usage: raven-ir check|dump|obligations|bounds|extract-quint|check-quint|quint-vectors|extract-lean|check-lean|lean-vectors [options] PATH...
  check PATH...        real 'odin check' first, then the verification-fragment check
  dump PATH            canonical JSON IR
  obligations          explicit overflow / partial-operation obligations
  bounds PATH          loops / recursion without an explicit finite bound
  extract-quint PATH   executable Quint (stdout, or -o FILE)
  check-quint PATH FILE  fail unless FILE is the current extraction of PATH
  quint-vectors PATH -o FILE  Quint tests with the IR evaluator's results as expectations
  extract-lean PATH    standalone Lean 4 definitions (stdout, or -o FILE)
  check-lean PATH FILE   fail unless FILE is the current Lean extraction of PATH
  lean-vectors PATH -o FILE   Lean #guards with the IR evaluator's results as expectations
  --native PREFIX --native-import PATH  also emit a native driver and expectations for advanced vectors
  --quint-bound PROC=K   give an explicit loop or recursion bound for Quint
  build-worker [--force]   (re)build .raven/raven-ir if its sources changed
Every command accepts --fragment=core|advanced (default core). The advanced fragment imports
raven:spec; the real compiler check then gets -collection:raven=$RAVEN_SPEC_ROOT
(default tests/parity_native) and any extra flags in $RAVEN_ODIN_FLAGS.
RAVEN_IR_NO_ODIN_CHECK=1 skips the real-compiler check.`

IR_ATTRIBUTE :: "-custom-attribute:raven_checked,raven_wrap"
IR_WORKER :: ".raven/raven-ir"
IR_STAMP :: ".raven/raven-ir.stamp"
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
	when ODIN_OS == .Darwin {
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
// content of every .odin file below ir/. Content (not mtimes) decides, so copies, checkouts
// and `touch` neither cause nor hide rebuilds.
ir_source_fingerprint :: proc() -> (fp: string, ok: bool) {
	h := fnv_new()
	fnv_string(&h, IR_BUILD_FLAGS)
	fnv_string(&h, IR_ATTRIBUTE)
	files := make([dynamic]string)
	if !walk_files("ir", ".odin", &files, include_file_links = ODIN_OS == .Darwin) {
		return "", false
	}
	for rel in sorted(files[:]) {
		text, read_ok := ir_read_source(join_path("ir", rel))
		if !read_ok {
			return "", false
		}
		fnv_string(&h, rel)
		fnv_string(&h, text)
	}
	return fmt.aprintf("%016x", h.h), true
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
ir_binary_digest :: proc() -> string {
	data, err := os.read_entire_file(IR_WORKER, context.allocator)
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
ensure_ir_worker :: proc(force: bool) -> int {
	if !os.is_directory("ir/cmd") {
		return fail(EXIT_FAILURE, "ir/cmd not found; run from the repository root")
	}
	src, src_ok := ir_source_fingerprint()
	if !src_ok {
		return fail(EXIT_FAILURE, "cannot fingerprint ir/")
	}
	odin_fp, odin_code := ir_odin_fingerprint()
	if !force && is_executable_file(IR_WORKER) {
		if text, ok := read_text(IR_STAMP); ok {
			if stamp, parsed := ir_parse_stamp(text); parsed && stamp.src == src {
				bin := ir_binary_digest()
				if bin != "" && stamp.bin == bin && (odin_code != 0 || stamp.odin == odin_fp) {
					return 0
				}
			}
		}
	}
	if odin_code != 0 {
		return fail(
			EXIT_NOT_FOUND if odin_code == EXIT_NOT_FOUND else EXIT_FAILURE,
			"the IR worker must be built but `odin version` failed (is `odin` on PATH?)",
		)
	}
	if code := build_paths("prepare"); code != 0 {return code}
	if !mkdir_p(".raven") {
		return fail(EXIT_FAILURE, "cannot create .raven")
	}
	tmp := fmt.aprintf("%s.new.%d", IR_WORKER, os.get_pid())
	defer os.remove(tmp)
	code := run({"odin", "build", "ir/cmd", fmt.aprintf("-out:%s", tmp), IR_BUILD_FLAGS, IR_ATTRIBUTE})
	if code != 0 {
		return code
	}
	if err := os.rename(tmp, IR_WORKER); err != nil {
		return fail(EXIT_FAILURE, "cannot publish %s: %v", IR_WORKER, err)
	}
	stamp := Ir_Stamp{src, odin_fp, ir_binary_digest()}
	if stamp.bin == "" {
		return fail(EXIT_FAILURE, "%s is missing or empty after the build", IR_WORKER)
	}
	stamp_tmp := fmt.aprintf("%s.new.%d", IR_STAMP, os.get_pid())
	defer os.remove(stamp_tmp)
	if err := os.write_entire_file(stamp_tmp, transmute([]byte)ir_stamp_text(stamp)); err != nil {
		return fail(EXIT_FAILURE, "cannot write %s: %v", stamp_tmp, err)
	}
	if err := os.rename(stamp_tmp, IR_STAMP); err != nil {
		return fail(EXIT_FAILURE, "cannot publish %s: %v", IR_STAMP, err)
	}
	return 0
}

// The Odin source operands of `args` (the arguments after the command): option values
// (-o FILE, --module NAME, ...) and options are not sources, and neither is the .qnt/.lean
// operand that ends a check-quint / check-lean invocation.
ir_check_operands :: proc(cmd: string, parsed: irargs.Options) -> []string {
 paths := parsed.paths[:]
 if cmd == "check-quint" || cmd == "check-lean" {return paths[:len(paths)-1]}
 return paths
}

ir_collection_flags :: proc(advanced: bool) -> []string {
 flags := make([dynamic]string)
 if advanced {
  root := os.get_env_alloc("RAVEN_SPEC_ROOT", context.allocator)
  append(&flags, fmt.aprintf("-collection:raven=%s", root if root != "" else "tests/parity_native"))
 }
 append(&flags, ..split_flags(os.get_env_alloc("RAVEN_ODIN_FLAGS", context.allocator)))
 return flags[:]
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
		return ensure_ir_worker(force)
	case !ir_is_command(cmd):
		fmt.eprintln(IR_USAGE)
		return EXIT_USAGE
	}

	parsed, diagnostic := irargs.parse(cmd, args[1:])
	if diagnostic != "" {fmt.eprintln(diagnostic); return EXIT_USAGE}
	has_output := parsed.output != ""
	if cmd == "quint-vectors" || cmd == "lean-vectors" || ((cmd == "extract-quint" || cmd == "extract-lean") && has_output) {
		if code := build_paths("prepare"); code != 0 {return code}
	}
	if code := ensure_ir_worker(false); code != 0 {
		return code
	}

	// The Odin compiler is the first gate: the source must be a valid Odin package.
	if os.get_env_alloc("RAVEN_IR_NO_ODIN_CHECK", context.allocator) != "1" {
		extra := ir_collection_flags(parsed.advanced)
		operands := ir_check_operands(cmd, parsed)
		for operand in operands {
			argv := make([dynamic]string)
			append(&argv, "odin", "check", operand)
			if !os.is_directory(operand) {
				append(&argv, "-file")
			}
			append(&argv, "-no-entry-point")
			append(&argv, ..extra)
			append(&argv, IR_ATTRIBUTE)
			if code := run(argv[:]); code != 0 {
				return code
			}
		}
	}

	argv := make([dynamic]string)
	append(&argv, IR_WORKER)
	append(&argv, ..args)
	return run(argv[:])
}
