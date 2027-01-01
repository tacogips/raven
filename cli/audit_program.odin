package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "../reuse"
import rule "../reuse/rule"

AUDIT_READY :: "raven-lean-audit 1"
AUDIT_NAME :: "raven-audit"
AUDIT_OPT :: "-O1"

Audit_Program :: struct {
	// lifetime: the Program owns its executable path and read lock.
	program: reuse.Program,
}

audit_program_close :: proc(p: ^Audit_Program) {
	if p.program.path != "" {reuse.program_close(&p.program)}
}

audit_cache_dir :: proc(variable, fallback: string) -> string {
	dir, set := os.lookup_env_alloc(variable, context.allocator)
	if set {return dir}
	home, known := home_directory()
	return join_path(home, fallback) if known else ""
}

Audit_Toolchain :: struct {
	// lifetime: paths belong to the caller's arena.
	exe, dir, leanc, lib: string,
	key: rule.Digest,
}

// The executable spelling chooses its sibling compiler. Only the identity in the
// cache key follows links. Proxies without a sibling toolchain use the interpreter.
audit_toolchain :: proc(lean: string) -> Audit_Toolchain {
	when ODIN_OS == .Windows {return {}}
	exe, found := find_tool(lean, false)
	if !found {return {}}
	dir := dirname(absolute(exe))
	exe = join_path(dir, basename(exe))
	leanc := join_path(dir, "leanc")
	lib := join_path(dirname(dir), "lib/lean")
	init := join_path(lib, "Init.olean")
	suffix :: ".dylib" when ODIN_OS == .Darwin else ".so"
	if !is_executable_file(leanc) || !os.is_file(init) ||
		!os.is_file(join_path(lib, "libleanshared" + suffix)) {return {}}

	files, list_err := os.read_directory_by_path(lib, -1, context.allocator)
	if list_err != nil {return {}}
	defer os.file_info_slice_delete(files, context.allocator)
	slice.sort_by(files, proc(a, b: os.File_Info) -> bool {return a.name < b.name})
	key_parts, alloc_err := make([dynamic]string, 0, len(files) + 5)
	if alloc_err != nil {return {}}
	defer delete(key_parts)
	_, append_err := append(&key_parts, fmt.aprintf("%s\n%v %v\n--root -c %s -lleanshared -L -Wl,-rpath,\n",
		AUDIT_READY, ODIN_OS, ODIN_ARCH, AUDIT_OPT))
	if append_err != nil {return {}}
	for path in ([]string{exe, leanc, init}) {
		witness := audit_tool_witness(path)
		if witness == "" {return {}}
		if _, err := append(&key_parts, witness); err != nil {return {}}
	}
	for f in files {
		if !strings.has_prefix(f.name, "libleanshared") {continue}
		witness := audit_tool_witness(join_path(lib, f.name))
		if witness == "" {return {}}
		if _, err := append(&key_parts, witness); err != nil {return {}}
	}
	if _, err := append(&key_parts, AUDIT_PROGRAM); err != nil {return {}}
	return {exe, dir, leanc, lib, reuse.content_digest(strings.concatenate(key_parts[:]))}
}

audit_program_open :: proc(lean, results: string) -> Audit_Program {
	toolchain := audit_toolchain(lean)
	if toolchain.exe == "" {return {}}
	exe, dir, leanc, lib, key := toolchain.exe, toolchain.dir, toolchain.leanc, toolchain.lib, toolchain.key
	now := rule.Inputs{known = true, key = key, witness = key}
	root := audit_cache_dir("RAVEN_LEAN_AUDIT_DIR", ".cache/raven/lean-audit")
	if !is_absolute(root) {return audit_program_failed(results, "cache directory must be absolute")}
	store := reuse.Program_Store{dir = join_path(root, "v1"), limit = 64 * 1024 * 1024}

	if program, hit := reuse.program_open(store, false, now, AUDIT_NAME, context.allocator); hit {
		return {program}
	}
	lock, locked := reuse.key_lock(store, key, true, context.allocator)
	if locked != .Locked {return audit_program_failed(results, "cannot lock the cache")}
	defer reuse.file_unlock(&lock)
	if results != "" && os.is_file(join_path(results, "no-program")) {return {}}
	if program, hit := reuse.program_after_key(store, false, now, AUDIT_NAME, context.allocator); hit {
		return {program}
	}
	work, work_err := reuse.work_begin(store, AUDIT_NAME, context.allocator)
	if work_err != .None {return audit_program_failed(results, "cannot create the build directory")}
	defer reuse.work_discard(&work)
	source := join_path(work.dir, "Audit.lean")
	c_file := join_path(work.dir, "audit.c")
	if err := os.write_entire_file(source, transmute([]byte)AUDIT_PROGRAM); err != nil {
		return audit_program_failed(results, "cannot write Audit.lean")
	}
	env := env_with({audit_path_env(dir)}, {"LEAN_PATH", "LEAN_SYSROOT", "LEAN_CC", "RAVEN_AUDIT_RESULTS", "RAVEN_AUDIT_LEAN_PATH"})
	if child, err := run_captured({exe, strings.concatenate({"--root=", work.dir}), "-c", c_file, source}, env); err.kind != "" || child.status != 0 {
		return audit_program_failed(results, "lean -c failed")
	}
	if child, err := run_captured({leanc, AUDIT_OPT, "-o", work.program, c_file, "-lleanshared",
		strings.concatenate({"-L", lib}), strings.concatenate({"-Wl,-rpath,", lib})}, env); err.kind != "" || child.status != 0 {
		return audit_program_failed(results, "leanc failed")
	}
	if child, err := run_captured({work.program, "--ready"}, env); err.kind != "" || child.status != 0 ||
		string(child.stdout) != AUDIT_READY + "\n" {
		return audit_program_failed(results, "compiled program failed its readiness check")
	}
	program, err := reuse.program_publish(store, &work, rule.record_of(.Passed, now), AUDIT_NAME, AUDIT_NAME, context.allocator)
	if err != .None {return audit_program_failed(results, "cannot publish the program")}
	return {program}
}

@(private = "file")
audit_tool_witness :: proc(path: string) -> string {
	vars: Attempt
	real, ok := resolve_path(&vars, path, true)
	if !ok {return ""}
	info, err := os.stat(real, context.allocator)
	if err != nil {return ""}
	defer os.file_info_delete(info, context.allocator)
	if info.type != .Regular {return ""}
	return fmt.aprintf("%q %d %d %d %d\n", real, info.device, info.inode, info.size, info.modification_time._nsec)
}

@(private = "file")
audit_program_failed :: proc(results, reason: string) -> Audit_Program {
	if results != "" {
		path := join_path(results, "no-program")
		if os.is_file(path) {return {}}
		publish_files({{path, reason}})
	}
	fmt.eprintfln("raven: cannot compile the Lean audit: %s; interpreting it", reason)
	return {}
}
