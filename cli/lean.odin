package main

// raven-lean: prove, audit, bindings, build, run, olean.

import "core:fmt"
import "core:os"
import "core:strings"

LEAN_USAGE :: `raven-lean prove [file]            compile with warnings as errors, then audit axioms
raven-lean audit [file]            axiom audit only
raven-lean bindings [file]         regenerate the checked-in Odin bindings
raven-lean bindings --check [file] fail unless the checked-in bindings are current
raven-lean bindings --all [PATH...]  renew every checked-in bindings file of the project
raven-lean build [file] [package]  check bindings, build the Lean library and the Odin package
raven-lean run [file] [package]    build, then run the Odin binary
raven-lean olean file              compile file (and the local modules it imports) to $RAVEN_LEAN_OLEAN
raven-lean audit-file axioms|defs FILE           audit one file with the caller's LEAN_PATH
raven-lean audit-file exports FILE OUT.json      write the elaborated type of every export
raven-lean bindings-file MODULE.c EXPORTS.json [ODIN_PACKAGE [LIBRARY]]
prove and audit first build every local module the file imports (import proofs.extracted.X ->
proofs/extracted/X.lean), audit its definitions (no sorry, no axiom, no code-replacing attribute) and
put the .olean files on LEAN_PATH, so a proof file can import an extraction from raven-ir.
Environment (defaults keep the starter layout):
		RAVEN_LEAN_SRC       root that local imports are resolved in (.)
		RAVEN_LEAN_OLEAN     where local .olean files go           (.raven/olean)
		For files inside the active managed run, these defaults are the run directory
		and its olean subdirectory, respectively. Explicit settings take precedence.
		RAVEN_LEAN_BINDINGS  checked-in bindings file          (lean-odin/lean.odin)
		RAVEN_LEAN_PACKAGE   Odin package name of the bindings (lean_odin)
		RAVEN_LEAN_LIB       library name: lib<name>.dylib|so  (raven)
		RAVEN_LEAN_OUT       build directory                   (.raven)
		RAVEN_LEAN_BIN       Odin output binary                ($RAVEN_LEAN_OUT/app)`

env_or :: proc(key, def: string) -> string {
	v := os.get_env_alloc(key, context.allocator)
	return v if v != "" else def
}

Lean_Ctx :: struct {
	src_root:  string,
	olean_dir: string, // absolute
	built:     map[string]bool,
}

// Select the same Lean executable for Raven and the audit. Keep PATH
// intact so Odin links with the caller's native toolchain.
use_mise_lean :: proc() -> int {
	if os.get_env_alloc("RAVEN_TOOL_LEAN", context.allocator) != "" {
		return 0
	}
	if _, found := find_tool("mise"); !found {
		return 0
	}
	out, code := run_capture({"mise", "where", "github:leanprover/lean4"})
	dir := strings.trim_space(out)
	if code != 0 || dir == "" {
		return 0
	}
	lean := join_path(dir, "bin/lean.exe" when ODIN_OS == .Windows else "bin/lean")
	if !is_executable_file(lean) {
		return 0
	}
	if err := os.set_env("RAVEN_TOOL_LEAN", lean); err != nil {
		return fail(EXIT_FAILURE, "cannot set RAVEN_TOOL_LEAN: %v", err)
	}
	return 0
}

is_blank :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\v' || c == '\f' || c == '\r'
}

// Drops leading blanks, then the word `word` when it is followed by a blank.
skip_word :: proc(s, word: string) -> (rest: string, found: bool) {
	n := 0
	for n < len(s) && is_blank(s[n]) {
		n += 1
	}
	t := s[n:]
	if strings.has_prefix(t, word) && len(t) > len(word) && is_blank(t[len(word)]) {
		return t[len(word):], true
	}
	return t, false
}

// Only the explicit olean command publishes artifacts. Each compilation uses
// its own search directory so unrecognised imports cannot resolve to previously
// generated local modules, and another verifier cannot remove our dependencies.
publish_oleans :: proc(root, scratch: string, validate: bool) -> int {
	files := make([dynamic]string)
	if !walk_files(scratch, ".olean", &files) || len(files) == 0 {
		return fail(EXIT_FAILURE, "no Lean modules produced in %s", scratch)
	}
	if validate {
		for rel in files {
			if !lean_output_safe(root, rel) {return fail(EXIT_USAGE, "unsafe managed Lean output")}
		}
	}
	for rel in files {
		dst := join_path(root, rel)
		if !mkdir_p(dirname(dst)) {
			return fail(EXIT_FAILURE, "cannot create %s", dirname(dst))
		}
		if err := os.rename(join_path(scratch, rel), dst); err != nil {
			return fail(EXIT_FAILURE, "cannot publish %s: %v", dst, err)
		}
	}
	return 0
}

// The module named by an `import a.b.C` line. Lean accepts leading blanks and the modifiers
// `public`, `meta` before `import` and `all` after it; a line this does not recognise is not
// skipped silently, the local search path starts empty.
parse_import :: proc(line: string) -> (module: string, ok: bool) {
	rest := line
	for modifier in ([]string{"public", "meta"}) {
		rest, _ = skip_word(rest, modifier)
	}
	n := 0
	for n < len(rest) && is_blank(rest[n]) {
		n += 1
	}
	rest = rest[n:]
	if !strings.has_prefix(rest, "import") {
		return
	}
	rest = rest[len("import"):]
	n = 0
	for n < len(rest) && is_blank(rest[n]) {
		n += 1
	}
	if n == 0 {
		return
	}
	rest = rest[n:]
	rest, _ = skip_word(rest, "all")
	n = 0
	for n < len(rest) && is_blank(rest[n]) {
		n += 1
	}
	rest = rest[n:]
	m := 0
	for m < len(rest) {
		c := rest[m]
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '.' {
			m += 1
		} else {
			break
		}
	}
	if m == 0 {
		return
	}
	return rest[:m], true
}

// Every `import a.b.C` of `file` whose a/b/C.lean exists under src_root is a local module.
lean_build_imports :: proc(ctx: ^Lean_Ctx, file: string) -> int {
	text, ok := read_text(file)
	if !ok {
		return 0
	}
	for line in strings.split_lines(text) {
		module, is_import := parse_import(line)
		if !is_import {
			continue
		}
		slashed, _ := strings.replace_all(module, ".", "/")
		rel := strings.concatenate({slashed, ".lean"})
		if !os.is_file(join_path(ctx.src_root, rel)) {
			continue
		}
		if code := lean_build_module(ctx, rel); code != 0 {
			return code
		}
	}
	return 0
}

// Compiles one local module (path relative to src_root) to the olean directory, local
// imports first, and audits its definitions.
lean_build_module :: proc(ctx: ^Lean_Ctx, rel: string) -> int {
	if rel in ctx.built {
		return 0
	}
	ctx.built[rel] = true
	source := join_path(ctx.src_root, rel)
	if code := lean_build_imports(ctx, source); code != 0 {
		return code
	}
	stem := strings.trim_suffix(rel, ".lean")
	olean := join_path(ctx.olean_dir, strings.concatenate({stem, ".olean"}))
	if !mkdir_p(dirname(olean)) {
		return fail(EXIT_FAILURE, "cannot create %s", dirname(olean))
	}
	code := run({"lean", "-DwarningAsError=true", fmt.aprintf("--root=%s", ctx.src_root), "-o", olean, source})
	if code != 0 {
		return code
	}
	return audit_file("defs", source, "")
}

// `^[A-Za-z][A-Za-z0-9_/]*$`, no "//" and no trailing "/".
valid_module_path :: proc(module: string) -> bool {
	m := strings.trim_prefix(module, ".raven/")
	if len(m) == 0 || !((m[0] >= 'A' && m[0] <= 'Z') || (m[0] >= 'a' && m[0] <= 'z')) {
		return false
	}
	for c in transmute([]byte)m {
		ok := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '/'
		if !ok {
			return false
		}
	}
	return !strings.contains(module, "//") && !strings.has_suffix(module, "/")
}

lean_inside :: proc(path, root: string) -> bool {
	return strings.has_prefix(path, join_path(root, ""))
}

lean_output_safe :: proc(output, rel: string) -> bool {
	parent := dirname(join_path(output, rel)) if rel != "" else output
	for {
		info, err := os.lstat(parent, context.allocator)
		if err == nil && info.type != .Directory {return false}
		if parent == output {return true}
		next := dirname(parent)
		if next == parent || !lean_inside(next, output) && next != output {return false}
		parent = next
	}
}

lean_preflight :: proc(root, output, file, rel: string, sources, outputs: bool, seen: ^map[string]bool) -> bool {
	if rel in seen^ {return true}
	seen^[rel] = true
	if sources {
		resolved, err := os.get_absolute_path(file, context.allocator)
		if err != nil || !lean_inside(resolved, root) {return false}
	}
	if outputs && !lean_output_safe(output, strings.concatenate({strings.trim_suffix(rel, ".lean"), ".olean"})) {return false}
	text, ok := read_text(file)
	if !ok {return true}
	for line in strings.split_lines(text) {
		module, found := parse_import(line)
		if !found {continue}
		slashed, _ := strings.replace_all(module, ".", "/")
		child := strings.concatenate({slashed, ".lean"})
		path := join_path(root, child)
		if os.is_file(path) && !lean_preflight(root, output, path, child, sources, outputs, seen) {return false}
	}
	return true
}

// Whether the checked-in file equals the generated text; on mismatch prints diff -u via a temp file.
same_bindings_text :: proc(checked_in, diff_dir, diff_name, generated: string) -> bool {
	old, old_ok := read_text(checked_in)
	if old_ok && old == generated {return true}
	if _, have_diff := find_tool("diff"); have_diff {
		if tmp_dir, tmp_err := os.make_directory_temp(diff_dir, "bindings.", context.allocator); tmp_err == nil {
			defer os.remove_all(tmp_dir)
			tmp_file := join_path(tmp_dir, diff_name)
			if publish_files({{tmp_file, generated}}).kind == "" {
				run({"diff", "-u", checked_in, tmp_file})
			}
		}
	}
	return false
}

// Whether the checked-in file equals the generated text; the difference is printed.
same_bindings :: proc(checked_in, generated_path, generated: string) -> bool {
	old, old_ok := read_text(checked_in)
	if old_ok && old == generated {return true}
	if _, have_diff := find_tool("diff"); have_diff {
		run({"diff", "-u", checked_in, generated_path})
	}
	return false
}

cmd_lean :: proc(args: []string) -> int {
	command := args[0] if len(args) > 0 else "help"
	rest := args[1:] if len(args) > 0 else args
	switch command {
	case "audit-file":
		if code := use_mise_lean(); code != 0 {return code}
		operand :: proc(args: []string, i: int) -> string {return args[i] if i < len(args) else ""}
		return audit_file(operand(rest, 0), operand(rest, 1), operand(rest, 2))
	case "bindings-file":
		text, code := bindings_text(rest)
		if code == 0 {return write_stdout(text)}
		return code
	case "prove", "audit", "build", "run", "bindings", "olean":
	case "", "help", "--help":
		fmt.println(LEAN_USAGE)
		return 0
	case:
		fmt.eprintln(LEAN_USAGE)
		return EXIT_USAGE
	}
	if command == "bindings" && len(rest) > 0 && rest[0] == "--all" {
		return cmd_renew(.Bindings, false, rest[1:])
	}
	check_bindings := command == "bindings" && len(rest) > 0 && rest[0] == "--check"
	if check_bindings {rest = rest[1:]}
	if code := use_mise_lean(); code != 0 {
		return code
	}

	file := rest[0] if len(rest) > 0 && rest[0] != "" else "proofs/Verified.lean"
	if !os.is_file(file) {
		fmt.eprintfln("No such Lean file: %s", file)
		return EXIT_USAGE
	}

	run_root := managed_run_root() if command == "olean" || command == "prove" || command == "audit" else ""
	canonical, canonical_err := os.get_absolute_path(file, context.allocator)
	managed := run_root != "" && canonical_err == nil && lean_inside(canonical, run_root)
	explicit_src := os.get_env_alloc("RAVEN_LEAN_SRC", context.allocator) != ""
	explicit_out := os.get_env_alloc("RAVEN_LEAN_OLEAN", context.allocator) != ""
	if run_root != "" && !managed && !explicit_src {
		ancestor := dirname(absolute(file))
		for {
			resolved, err := os.get_absolute_path(ancestor, context.allocator)
			if err == nil && (resolved == run_root || lean_inside(resolved, run_root)) {
				return fail(EXIT_USAGE, "Lean source escapes managed run: %s", file)
			}
			parent := dirname(ancestor)
			if parent == ancestor {break}
			ancestor = parent
		}
	}
	// Lean resolves symlinks before checking that the source lies under --root.
	default_root := "."
	if command == "olean" && strings.has_prefix(strings.trim_prefix(file, "./"), ".raven/") {
		default_root = ".raven"
		file = strings.trim_prefix(file, "./")
	}
	if managed {default_root = run_root}
	default_output := ".raven/olean"
	if managed {default_output = join_path(run_root, "olean")}
	ctx := Lean_Ctx {
		src_root  = env_or("RAVEN_LEAN_SRC", default_root),
		olean_dir = absolute(env_or("RAVEN_LEAN_OLEAN", default_output)),
	}
	module_rel := ""
	if command == "olean" {
		root, root_err := os.get_absolute_path(ctx.src_root, context.allocator)
		source, file_err := os.get_absolute_path(file, context.allocator)
		prefix := join_path(root, "")
		if root_err != nil || file_err != nil || !strings.has_prefix(source, prefix) || !strings.has_suffix(source, ".lean") {
			fmt.eprintfln("%s is not under RAVEN_LEAN_SRC=%s", file, ctx.src_root)
			return EXIT_USAGE
		}
		module_rel = strings.trim_prefix(source, prefix)
		if !valid_module_path(strings.trim_suffix(module_rel, ".lean")) {
			return fail(EXIT_USAGE, "%s is not a valid module under RAVEN_LEAN_SRC=%s", file, ctx.src_root)
		}
	}
	if managed && (!explicit_src || !explicit_out) {
		seen := make(map[string]bool)
		if !lean_preflight(ctx.src_root, ctx.olean_dir, file, module_rel, !explicit_src, !explicit_out && command == "olean", &seen) {
			return fail(EXIT_USAGE, "unsafe managed Lean path: %s", file)
		}
	}
	if managed && !explicit_out && !lean_output_safe(ctx.olean_dir, "") {return fail(EXIT_USAGE, "unsafe managed Lean output")}
	if command == "prove" || command == "audit" || command == "olean" {
		if code := build_paths("prepare"); code != 0 {return code}
	}
	output := ctx.olean_dir
	private_modules := command == "prove" || command == "audit" || command == "olean"
	if private_modules {
		if !mkdir_p(output) {
			return fail(EXIT_FAILURE, "cannot create %s", output)
		}
		scratch, err := os.make_directory_temp(output, "verify.", context.allocator)
		if err != nil {
			return fail(EXIT_FAILURE, "cannot create a private Lean directory: %v", err)
		}
		ctx.olean_dir = scratch
	}
	defer if private_modules {
		os.remove_all(ctx.olean_dir)
	}
	lean_path := os.get_env_alloc("LEAN_PATH", context.allocator)
	os.set_env("LEAN_PATH", fmt.aprintf("%s%c%s", ctx.olean_dir, PATH_SEP, lean_path) if lean_path != "" else ctx.olean_dir)

	switch command {
	case "olean":
		if code := lean_build_module(&ctx, module_rel); code != 0 {
			return code
		}
		return publish_oleans(output, ctx.olean_dir, managed && !explicit_out)
	case "prove", "audit":
		// Proof checking accepts any readable Lean file (as in Stage 1).
		if code := lean_build_imports(&ctx, file); code != 0 {
			return code
		}
		if command == "prove" {
			compile_args := []string{"lean", "-DwarningAsError=true", file}
			if managed && !explicit_src {compile_args = {"lean", "-DwarningAsError=true", fmt.aprintf("--root=%s", run_root), canonical}}
			if code := run(compile_args); code != 0 {
				return code
			}
		}
		return audit_file("axioms", file, "")
	}

	// build / run / bindings: generated bindings and libraries need a well-formed module path.
	module := strings.trim_prefix(file, "./")
	if !strings.has_suffix(module, ".lean") {
		fmt.eprintfln("Lean file must end in .lean: %s", file)
		return EXIT_USAGE
	}
	module = strings.trim_suffix(module, ".lean")
	if !valid_module_path(module) {
		fmt.eprintfln("Use a relative module path with alphanumeric names: %s", file)
		return EXIT_USAGE
	}

	// Resolved before prepare, which creates .raven.
	runtime_c := ""
	if command == "build" || command == "run" {
		path, path_code := support_path("lean-odin/runtime.c")
		if path_code != 0 {return path_code}
		runtime_c = path
	}
	if code := build_paths("prepare"); code != 0 {return code}
	out := env_or("RAVEN_LEAN_OUT", ".raven")
	lib := env_or("RAVEN_LEAN_LIB", "raven")
	package_name := env_or("RAVEN_LEAN_PACKAGE", "lean_odin")
	checked_in := env_or("RAVEN_LEAN_BINDINGS", "lean-odin/lean.odin")
	if !mkdir_p(out) {
		return fail(EXIT_FAILURE, "cannot create %s", out)
	}
	c_file := join_path(out, fmt.aprintf("%s.c", lib))
	exports := join_path(out, fmt.aprintf("%s.exports.json", lib))
	bindings := join_path(out, fmt.aprintf("%s.odin", lib))

	// The proofs must hold before anything is generated from them.
	if code := run({"lean", "-DwarningAsError=true", file}); code != 0 {
		return code
	}
	if code := audit_file("axioms", file, ""); code != 0 {
		return code
	}
	if code := audit_file("exports", file, exports); code != 0 {
		return code
	}
	// A scratch source can live outside the checkout through the .raven link.
	compile := []string{"lean", "-DwarningAsError=true", "-c", c_file, file}
	if strings.has_prefix(module, ".raven/") {
		compile = {"lean", "-DwarningAsError=true", "--root=.raven", "-c", c_file, file}
	}
	if code := run(compile); code != 0 {
		return code
	}
	generated, generated_code := bindings_text({c_file, exports, package_name, lib})
	if generated_code != 0 {
		return generated_code
	}
	if check_bindings {
		if same_bindings_text(checked_in, out, basename(bindings), generated) {return 0}
		fmt.eprintfln("stale: %s; renew it with raven lean bindings --all %s", checked_in, checked_in)
		return 1
	}
	if err := publish_files({{bindings, generated}}); err.kind != "" {
		return fail(EXIT_FAILURE, "cannot write %s: %s", bindings, err.message)
	}
	if command == "bindings" {
		// A new project has no lean-odin directory yet. An explicit RAVEN_LEAN_BINDINGS keeps
		// failing when its directory is missing.
		if os.get_env_alloc("RAVEN_LEAN_BINDINGS", context.allocator) == "" && !mkdir_p(dirname(checked_in)) {
			return fail(EXIT_FAILURE, "cannot create %s", dirname(checked_in))
		}
		if err := publish_files({{checked_in, generated}}); err.kind != "" {
			return fail(EXIT_FAILURE, "cannot update %s: %s", checked_in, err.message)
		}
		return 0
	}
	if !same_bindings(checked_in, bindings, generated) {
		fmt.eprintfln("Review ABI changes and run raven-lean bindings (stale: %s)", checked_in)
		return 1
	}

	// The module initializer must be unique in the generated C.
	c_text, _ := read_text(c_file)
	init_name := ""
	matches := 0
	INIT_PREFIX :: "LEAN_EXPORT lean_object* initialize_"
	for line in strings.split_lines(c_text) {
		if !strings.has_prefix(line, INIT_PREFIX) {
			continue
		}
		after := line[len("LEAN_EXPORT lean_object* "):]
		paren := strings.index_byte(after, '(')
		if paren < 0 || !strings.has_prefix(after[paren:], "(uint8_t") {
			continue
		}
		name := after[:paren]
		valid := len(name) > len("initialize_")
		for c in transmute([]byte)name {
			if !((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_') {
				valid = false
			}
		}
		if valid {
			init_name = name
			matches += 1
		}
	}
	if matches != 1 {
		return fail(EXIT_FAILURE, "Cannot find the module initializer in %s", c_file)
	}

	prefix_out, prefix_code := run_capture({"lean", "--print-prefix"})
	prefix := strings.trim_space(prefix_out)
	if prefix_code != 0 || prefix == "" {
		return fail(EXIT_FAILURE, "`lean --print-prefix` failed")
	}
	lean_lib := fmt.aprintf("%s/lib/lean", prefix)
	ext := "dylib" when ODIN_OS == .Darwin else "so"
	out_abs := absolute(out)
	cc := make([dynamic]string)
	append(
		&cc,
		"cc",
		fmt.aprintf("-I%s/include", prefix),
		"-shared",
		"-fPIC",
		fmt.aprintf("-DRAVEN_MODULE=%s", init_name),
		fmt.aprintf("-DRAVEN_LIB=%s", lib),
		c_file,
		runtime_c,
		fmt.aprintf("-L%s", lean_lib),
		"-lleanshared",
		fmt.aprintf("-Wl,-rpath,%s", lean_lib),
	)
	// The runtime symbols are suffixed with the library name so that several libraries can
	// live in one process. On ELF, -Bsymbolic keeps each library's internal (unprefixed l_*)
	// references bound to its own definitions.
	when ODIN_OS != .Darwin {
		append(&cc, "-Wl,-Bsymbolic")
	}
	append(&cc, "-o", join_path(out_abs, fmt.aprintf("lib%s.%s", lib, ext)))
	if code := run(cc[:]); code != 0 {
		return code
	}

	package_dir := rest[1] if len(rest) > 1 && rest[1] != "" else "src"
	bin := env_or("RAVEN_LEAN_BIN", join_path(out, "app"))
	// The quotes are part of the linker flag text: odin hands it to the system linker command.
	linker := fmt.aprintf("-extra-linker-flags:-L\"%s\" -Wl,-rpath,\"%s\"", out_abs, out_abs)
	if code := run({"odin", "build", package_dir, fmt.aprintf("-out:%s", bin), linker}); code != 0 {
		return code
	}
	if command == "run" {
		bin_abs, err := os.get_absolute_path(bin, context.allocator)
		if err != nil {return EXIT_FAILURE}
		return run({bin_abs}, allow_tool_override = false)
	}
	return 0
}
