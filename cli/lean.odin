package main

// raven-lean: prove, audit, bindings, build, run, olean.

import "core:fmt"
import "core:os"
import "core:strings"
import "../formal"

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
Verify can supply already compiled and audited local imports from its pass store.
Environment (defaults keep the starter layout):
		RAVEN_LEAN_SRC       root that local imports are resolved in (.)
		RAVEN_LEAN_OLEAN     where local .olean files go           (output directory/olean)
		For files inside the active managed run, these defaults are the run directory
		and its olean subdirectory, respectively. Explicit settings take precedence.
		RAVEN_LEAN_BINDINGS  checked-in bindings file          (lean-odin/lean.odin)
		RAVEN_LEAN_PACKAGE   Odin package name of the bindings (lean_odin)
		RAVEN_LEAN_LIB       library name: lib<name>.dylib|so  (raven)
		RAVEN_LEAN_OUT       build directory                   (output directory)
		RAVEN_LEAN_BIN       Odin output binary                ($RAVEN_LEAN_OUT/app)`

env_or :: proc(key, def: string) -> string {
	v := os.get_env_alloc(key, context.allocator)
	return v if v != "" else def
}

Lean_Ctx :: struct {
	src_root:  string,
	olean_dir: string, // absolute
	built:     map[string]bool,
	verified: Lean_Verified,
	taken: map[string]bool,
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
LEAN_SPLIT_SUFFIXES :: [4]string{".olean.server", ".olean.private", ".ir.sig", ".ir"}

lean_copy :: proc(source, target: string) -> bool {
	data, err := read_file(source)
	return err.kind == "" && publish_files({{target, string(data)}}).kind == ""
}

publish_oleans :: proc(root, scratch: string, validate: bool) -> int {
	files := make([dynamic]string)
	if !walk_files(scratch, ".olean", &files) || len(files) == 0 {
		return fail(EXIT_FAILURE, "no Lean modules produced in %s", scratch)
	}
	for rel in files {
		if validate && !lean_output_safe(root, rel) {return fail(EXIT_USAGE, "unsafe managed Lean output")}
		stem := join_path(root, strings.trim_suffix(rel, ".olean"))
		for suffix in LEAN_SPLIT_SUFFIXES {
			dst := strings.concatenate({stem, suffix})
			info, err := os.lstat(dst, context.allocator)
			if err == nil && info.type == .Directory {
				return fail(EXIT_FAILURE, "cannot publish %s: path is a directory", dst)
			}
		}
	}
	for rel in files {
		dst := join_path(root, rel)
		if !mkdir_p(dirname(dst)) {
			return fail(EXIT_FAILURE, "cannot create %s", dirname(dst))
		}
		stem := strings.trim_suffix(rel, ".olean")
		moved: [len(LEAN_SPLIT_SUFFIXES)]bool
		for suffix, i in LEAN_SPLIT_SUFFIXES {
			src_split := join_path(scratch, strings.concatenate({stem, suffix}))
			if !path_lexists(src_split) {continue}
			dst_split := join_path(root, strings.concatenate({stem, suffix}))
			if err := os.rename(src_split, dst_split); err != nil {
				return fail(EXIT_FAILURE, "cannot publish %s: %v", dst_split, err)
			}
			moved[i] = true
		}
		if err := os.rename(join_path(scratch, rel), dst); err != nil {
			return fail(EXIT_FAILURE, "cannot publish %s: %v", dst, err)
		}
		for suffix, i in LEAN_SPLIT_SUFFIXES {
			stale := join_path(root, strings.concatenate({stem, suffix}))
			if !moved[i] && path_lexists(stale) {
				if err := os.remove(stale); err != nil {
					return fail(EXIT_FAILURE, "cannot remove %s: %v", stale, err)
				}
			}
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
	if _, err := map_insert(&ctx.built, rel, true); err != nil {
		return fail(EXIT_FAILURE, "cannot track Lean module %s", rel)
	}
	if lean_take_verified(ctx, rel) {return 0}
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
	directory, dir_code := audit_directory()
	if dir_code != 0 {return dir_code}
	defer os.remove_all(directory)
	if !audit_take(directory, olean) {
		return audit_fail("cannot copy compiled module ", olean)
	}
	value, audit_code := audit_artifact(directory, source, "defs", ctx.olean_dir)
	if audit_code != 0 {return audit_code}
	_, result := validate_audit(value, "defs", source)
	return result
}

// `^[A-Za-z][A-Za-z0-9_/]*$`, no "//" and no trailing "/".
valid_module_path :: proc(module: string) -> bool {
	return formal.lean_module_stem_valid(module)
}

// Odin's Windows absolute-path helper is lexical. Use the same physical
// spelling as Output when identifying a Lean source below it.
lean_real_path :: proc(path: string) -> (resolved: string, ok: bool) {
	when ODIN_OS == .Windows {
		x: Attempt
		return resolve_path(&x, path, true)
	} else {
		absolute_path, err := os.get_absolute_path(path, context.allocator)
		return absolute_path, err == nil
	}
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

set_lean_path :: proc(olean_dir: string) {
	lean_path := os.get_env_alloc("LEAN_PATH", context.allocator)
	os.set_env("LEAN_PATH", fmt.aprintf("%s%c%s", olean_dir, PATH_SEP, lean_path) if lean_path != "" else olean_dir)
}

lean_operands_valid :: proc(args: []string, max_operands: int) -> bool {
	if len(args) > max_operands {return false}
	for arg in args {
		if strings.has_prefix(arg, "-") {return false}
	}
	return true
}

cmd_lean :: proc(args: []string) -> int {
	audit_read_environment()
	verified := lean_verified_read()
	command := args[0] if len(args) > 0 else "help"
	rest := args[1:] if len(args) > 0 else args
	switch command {
	case "audit-file":
		operand :: proc(args: []string, i: int) -> string {return args[i] if i < len(args) else ""}
		mode := operand(rest, 0)
		if !lean_operands_valid(rest, 3 if mode == "exports" else 2) {
			return fail(EXIT_USAGE, "invalid lean audit-file operands; see raven lean --help")
		}
		return audit_file(mode, operand(rest, 1), operand(rest, 2), select_tool = true)
	case "bindings-file":
		if !lean_operands_valid(rest, 4) {
			return fail(EXIT_USAGE, "invalid lean bindings-file operands; see raven lean --help")
		}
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
	if command == "bindings" && !check_bindings && len(rest) == 2 && lean_operands_valid(rest, 2) {
		return fail(EXIT_USAGE, "use raven lean bindings FILE; pass the Odin package directory to raven lean build or raven lean run")
	}
	if !lean_operands_valid(rest, 2 if command == "build" || command == "run" else 1) {
		return fail(EXIT_USAGE, "invalid lean %s operands; see raven lean --help", command)
	}
	file := rest[0] if len(rest) > 0 && rest[0] != "" else "proofs/Verified.lean"
	if !os.is_file(file) {
		fmt.eprintfln("No such Lean file: %s", file)
		return EXIT_USAGE
	}
	source := lean_source(file)
	if command == "olean" || command == "prove" || command == "audit" {
		return cmd_lean_modules(command, source, verified)
	}
	package_dir := rest[1] if len(rest) > 1 && rest[1] != "" else "src"
	return cmd_lean_native(command, source, package_dir, check_bindings)
}

// lifetime: the command arena owns every string.
Lean_Source :: struct {
	file, canonical, run_root: string,
	canonical_ok, in_run, in_output, explicit_src, explicit_out: bool,
	location: Output,
}

lean_source :: proc(file: string) -> Lean_Source {
	run_root := managed_run_root()
	canonical, canonical_ok := lean_real_path(file)
	in_run := run_root != "" && canonical_ok && lean_inside(canonical, run_root)
	x: Attempt
	location, found := find_output(&x, ".")
	in_output := found && !in_run && canonical_ok && lean_inside(canonical, location.dir)
	explicit_src := os.get_env_alloc("RAVEN_LEAN_SRC", context.allocator) != ""
	explicit_out := os.get_env_alloc("RAVEN_LEAN_OLEAN", context.allocator) != ""
	return Lean_Source{file, canonical, run_root, canonical_ok, in_run, in_output, explicit_src, explicit_out, location}
}

lean_escapes_run :: proc(s: Lean_Source) -> bool {
	run_root, in_run, explicit_src := s.run_root, s.in_run, s.explicit_src
	file, canonical, in_output, location := s.file, s.canonical, s.in_output, s.location
	if run_root != "" && !in_run && !explicit_src {
		if in_output {
			relative := canonical[len(join_path(location.dir, "")):]
			slash := strings.index_byte(relative, '/')
			top := relative[:slash] if slash >= 0 else relative
			if is_run_name(top) {return true}
		}
		ancestor := dirname(absolute(file))
		for {
			resolved, err := os.get_absolute_path(ancestor, context.allocator)
			if err == nil && (resolved == run_root || lean_inside(resolved, run_root)) {
				return true
			}
			parent := dirname(ancestor)
			if parent == ancestor {break}
			ancestor = parent
		}
	}
	return false
}

cmd_lean_modules :: proc(command: string, source: Lean_Source, verified: Lean_Verified) -> int {
	file, canonical, run_root := source.file, source.canonical, source.run_root
	managed, in_output, location := source.in_run, source.in_output, source.location
	explicit_src, explicit_out := source.explicit_src, source.explicit_out
	if lean_escapes_run(source) {return fail(EXIT_USAGE, "Lean source escapes managed run: %s", file)}
	// Lean resolves symlinks before checking that the source lies under --root.
	default_root := "."
	if command == "olean" && in_output {default_root = location.dir; file = canonical}
	if managed {default_root = run_root}
	default_output := join_path(location.dir, "olean")
	if managed {default_output = join_path(run_root, "olean")}
	ctx := Lean_Ctx {
		src_root  = env_or("RAVEN_LEAN_SRC", default_root),
		verified = verified,
		olean_dir = absolute(env_or("RAVEN_LEAN_OLEAN", default_output)),
	}
	module_rel := ""
	if command == "olean" {
		root, root_ok := lean_real_path(ctx.src_root)
		resolved, file_ok := lean_real_path(file)
		prefix := join_path(root, "")
		if !root_ok || !file_ok || !strings.has_prefix(resolved, prefix) || !strings.has_suffix(resolved, ".lean") {
			fmt.eprintfln("%s is not under RAVEN_LEAN_SRC=%s", file, ctx.src_root)
			return EXIT_USAGE
		}
		module_rel = strings.trim_prefix(resolved, prefix)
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
	if code := link_for_operands(os.get_env_alloc("RAVEN_LEAN_OLEAN", context.allocator)); code != 0 {return code}
	out, result := use_output()
	if result != 0 {return result}
	if !explicit_out && !managed {ctx.olean_dir = join_path(out.dir, "olean")}
	if code := use_mise_lean(); code != 0 {return code}

	output := ctx.olean_dir
	if !mkdir_p(output) {
		return fail(EXIT_FAILURE, "cannot create %s", output)
	}
	scratch, err := os.make_directory_temp(output, "verify.", context.allocator)
	if err != nil {
		return fail(EXIT_FAILURE, "cannot create a private Lean directory: %v", err)
	}
	defer os.remove_all(scratch)
	ctx.olean_dir = scratch
	set_lean_path(ctx.olean_dir)

	if command == "olean" {
		if code := lean_build_module(&ctx, module_rel); code != 0 {
			return code
		}
		return publish_oleans(output, ctx.olean_dir, managed && !explicit_out)
	}
	// Proof checking accepts any readable Lean file (as in Stage 1).
	if code := lean_build_imports(&ctx, file); code != 0 {
		return code
	}
	if command == "prove" {
		if root, ok := lean_real_path(ctx.src_root); ok && source.canonical_ok &&
		   lean_inside(canonical, root) && strings.has_suffix(canonical, ".lean") {
			directory, dir_code := audit_directory()
			if dir_code != 0 {return dir_code}
			defer os.remove_all(directory)
			olean := join_path(directory, AUDIT_MODULE + ".olean")
			operand := canonical if managed else file
			if code := run({"lean", "-DwarningAsError=true", fmt.aprintf("--root=%s", ctx.src_root), "-o", olean, operand}); code != 0 {
				return code
			}
			if info, stat_err := os.lstat(olean, context.allocator); stat_err != nil || info.type != .Regular {
				return fail(EXIT_FAILURE, "Lean wrote no module for %s", file)
			}
			value, audit_code := audit_artifact(directory, file, "axioms", ctx.olean_dir)
			if audit_code != 0 {return audit_code}
			_, result_code := validate_audit(value, "axioms", file)
			if result_code == 0 {lean_keep(&ctx, output, root, canonical, olean)}
			return result_code
		}
		compile_args := []string{"lean", "-DwarningAsError=true", file}
		if managed && !explicit_src {compile_args = {"lean", "-DwarningAsError=true", fmt.aprintf("--root=%s", run_root), canonical}}
		if code := run(compile_args); code != 0 {
			return code
		}
	}
	return audit_file("axioms", file, "", modules = ctx.olean_dir)
}

cmd_lean_native :: proc(command: string, source: Lean_Source, package_dir: string, check_bindings: bool) -> int {
	file, canonical, canonical_ok := source.file, source.canonical, source.canonical_ok
	in_output, location := source.in_output, source.location
	olean_dir := absolute(env_or("RAVEN_LEAN_OLEAN", join_path(location.dir, "olean")))
	// build / run / bindings: generated bindings and libraries need a well-formed module path.
	module := strings.trim_prefix(file, "./")
	if in_output {
		module = canonical[len(join_path(location.dir, "")):]
		file = canonical
	}
	if !strings.has_suffix(module, ".lean") {
		fmt.eprintfln("Lean file must end in .lean: %s", file)
		return EXIT_USAGE
	}
	module = strings.trim_suffix(module, ".lean")
	if !valid_module_path(module) {
		fmt.eprintfln("Use a relative module path with alphanumeric names: %s", file)
		return EXIT_USAGE
	}
	// Match the module name Lean previously inferred for C generation, including
	// the physical spelling of symlink targets and the root of Raven's output.
	source_root := location.dir if in_output else absolute(".")
	root, root_ok := lean_real_path(source_root)
	if !root_ok || !canonical_ok || !lean_inside(canonical, root) {
		return fail(EXIT_USAGE, "%s is not a Lean source under %s", file, source_root)
	}
	source_rel := canonical[len(join_path(root, "")):]
	lib := env_or("RAVEN_LEAN_LIB", "raven")
	package_name := env_or("RAVEN_LEAN_PACKAGE", "lean_odin")
	if !is_package_name(package_name) || !is_library_name(lib) {
		return fail(EXIT_USAGE, "Invalid Odin package or library name")
	}

	// Locate runtime sources before preparing output.
	runtime_c := ""
	if command == "build" || command == "run" {
		path, path_code := support_path("lean-odin/runtime.c")
		if path_code != 0 {return path_code}
		runtime_c = path
	}
	configured_out := os.get_env_alloc("RAVEN_LEAN_OUT", context.allocator)
	configured_bin := os.get_env_alloc("RAVEN_LEAN_BIN", context.allocator)
	configured_bindings := os.get_env_alloc("RAVEN_LEAN_BINDINGS", context.allocator)
	if code := link_for_operands(configured_out, os.get_env_alloc("RAVEN_LEAN_OLEAN", context.allocator), configured_bin, configured_bindings); code != 0 {return code}
	storage, setup_code := use_output()
	if setup_code != 0 {return setup_code}
	if code := use_mise_lean(); code != 0 {return code}
	out := env_or("RAVEN_LEAN_OUT", storage.dir)
	if !source.explicit_out {olean_dir = join_path(storage.dir, "olean")}
	set_lean_path(olean_dir)
	checked_in := env_or("RAVEN_LEAN_BINDINGS", "lean-odin/lean.odin")
	if !mkdir_p(out) {return fail(EXIT_FAILURE, "cannot create %s", out)}
	c_file := join_path(out, fmt.aprintf("%s.c", lib))
	exports := join_path(out, fmt.aprintf("%s.exports.json", lib))
	bindings := join_path(out, fmt.aprintf("%s.odin", lib))
	out_abs := absolute(out)
	ext := "dylib" when ODIN_OS == .Darwin else "so"
	library := join_path(out_abs, fmt.aprintf("lib%s.%s", lib, ext))
	bin := env_or("RAVEN_LEAN_BIN", join_path(out, "app"))
	native_locks: [dynamic]Veil_Lock
	defer for lock in native_locks {veil_unlock(lock)}
	when ODIN_OS != .Windows {
		if command != "bindings" {
			// Keep both artifacts owned through execution, even if a caller places
			// its executable outside the library directory.
			for path in ([]string{library, absolute(bin)}) {
				lock, locked := veil_lock(strings.concatenate({path, ".raven.lock"}), true, true, false)
				if !locked {return fail(EXIT_FAILURE, "cannot reserve native Lean output %s; check its directory or use separate RAVEN_LEAN_OUT and RAVEN_LEAN_BIN paths", path)}
				append(&native_locks, lock)
			}
		}
	}

	directory, dir_code := audit_directory()
	if dir_code != 0 {return dir_code}
	defer os.remove_all(directory)
	snapshot_root := join_path(directory, "source")
	snapshot := join_path(snapshot_root, source_rel)
	if err := make_directories(dirname(snapshot)); err.kind != "" {return report_uncaught(err)}
	audit_root := join_path(directory, "audit")
	if err := make_directories(audit_root); err.kind != "" {return report_uncaught(err)}
	content, read_err := read_file(canonical)
	if read_err.kind != "" {return report_uncaught(read_err)}
	if err := publish_files({{snapshot, string(content)}}); err.kind != "" {return report_uncaught(err)}

	// Keep the audited C input private through the ABI check and linking.
	private_c := join_path(directory, basename(c_file))
	value, printed, audit_code := audit_compile(audit_root, snapshot_root, snapshot, file, "bindings", c_file = private_c)
	if audit_code != 0 {return audit_code}
	table, result_code := validate_audit(value, "bindings", file)
	if result_code != 0 {return result_code}
	exports_text := audit_exports_text(table)
	if err := encode_error(exports_text); err.kind != "" {return report_uncaught(err)}

	if printed != "" {write_stdout(printed)}
	c_bytes, c_err := read_file(private_c)
	if c_err.kind != "" {return report_uncaught(c_err)}
	c_text, decode_err := decode_output(c_bytes)
	if decode_err.kind != "" {return report_uncaught(decode_err)}
	generated, render_err, render_ok := bindings_render(c_text, table, c_file, exports, package_name, lib)
	if !render_ok {
		write_stderr(strings.concatenate({render_err, "\n"}))
		return EXIT_FAILURE
	}
	if err := publish_files({{c_file, string(c_bytes)}, {exports, exports_text}}); err.kind != "" {
		return report_uncaught(err)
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

	init_name, init_ok := lean_initializer(c_text)
	if !init_ok {return fail(EXIT_FAILURE, "Cannot find the module initializer in %s", c_file)}
	if code := lean_link_library(lib, init_name, private_c, runtime_c, library); code != 0 {return code}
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

// lifetime: the returned initializer name borrows c_text.
lean_initializer :: proc(c_text: string) -> (string, bool) {
	// The module initializer must be unique in the generated C.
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
	if matches != 1 {return "", false}
	return init_name, true
}

lean_link_library :: proc(lib, init_name, private_c, runtime_c, library: string) -> int {
	prefix_out, prefix_code := run_capture({"lean", "--print-prefix"})
	prefix := strings.trim_space(prefix_out)
	if prefix_code != 0 || prefix == "" {
		return fail(EXIT_FAILURE, "`lean --print-prefix` failed")
	}
	lean_lib := fmt.aprintf("%s/lib/lean", prefix)
	cc := make([dynamic]string)
	append(
		&cc,
		"cc",
		fmt.aprintf("-I%s/include", prefix),
		"-shared",
		"-fPIC",
		fmt.aprintf("-DRAVEN_MODULE=%s", init_name),
		fmt.aprintf("-DRAVEN_LIB=%s", lib),
		private_c,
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
	append(&cc, "-o", library)
	return run(cc[:])
}
