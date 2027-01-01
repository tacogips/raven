#+build !windows
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "../reuse"

odin_compile_slot :: proc(slots: int) -> (reuse.File_Lock, bool) {
	if slots == 0 {return 0, true}
	dir := os.get_env_alloc("RAVEN_COMPILE_SLOT_DIR", context.allocator)
	if dir == "" {
		home, known := expand_user_text("~")
		if known {dir = join_path(home, ".cache/raven/compile-slots")}
	}
	if !is_absolute(dir) || (os.make_directory_all(dir) != nil && !os.is_directory(dir)) {
		fail(1, "cannot use compilation slot directory %s", dir)
		return 0, false
	}
	waited := false
	for {
		for i in 0..<slots {
			path := fmt.tprintf("%s/slot.%d", dir, i)
			lock, status := reuse.file_lock(path, false, false, true, context.allocator)
			if status == .Locked {return lock, true}
			if status == .Failed {fail(1, "cannot lock %s", path); return 0, false}
		}
		if !waited && posix.isatty(2) {
			fmt.eprintfln("raven: waiting for one of %d compilations", slots)
			waited = true
		}
		time.sleep(50*time.Millisecond)
	}
}

odin_exec_program :: proc(p: reuse.Program, args: []string) -> int {
	argv, err := make([]cstring, len(args)+2, context.allocator)
	if err != nil {out_of_memory()}
	path, path_err := strings.clone_to_cstring(p.path, context.allocator)
	if path_err != nil {out_of_memory()}
	argv[0] = path
	for arg, i in args {
		item, item_err := strings.clone_to_cstring(arg, context.allocator)
		if item_err != nil {out_of_memory()}
		argv[i+1] = item
	}
	if !reuse.program_inherit(p) {return fail(126, "cannot inherit shared lock on %s", p.path)}
	posix.execve(path, raw_data(argv), posix.environ)
	return fail(126, "cannot execute %s: %v", p.path, posix.errno())
}

build_odin_destination :: proc(path, store: string) -> string {
	dir, name := os.split_path(path)
	if name == "" || name == "." || name == ".." {return ""}
	resolved, err := os.get_absolute_path(dir, context.allocator)
	if err != nil {return ""}
	root, root_err := os.get_absolute_path(path_parent(store), context.allocator)
	if root_err != nil {return ""}
	target := join_path(resolved, name)
	if path_is_relative_to(target, join_path(root, "program-store")) {return ""}
	real_store, store_err := os.get_absolute_path(store, context.allocator)
	if store_err == nil && path_is_relative_to(target, real_store) {return ""}
	return target
}

copy_odin_program :: proc(p: reuse.Program, destination: string) -> bool {
	parent, name := os.split_path(destination)
	temp, err := os.make_directory_temp(parent, fmt.tprintf("%s.new.%d.", name, os.get_pid()), context.allocator)
	if err != nil {return false}
	defer os.remove_all(temp)
	staged := join_path(temp, name)
	if os.copy_file(staged, p.path) != nil ||
	   os.chmod(staged, {.Read_User, .Write_User, .Execute_User, .Read_Group, .Execute_Group, .Read_Other, .Execute_Other}) != nil {
		return false
	}
	when ODIN_OS == .Darwin {
		source := fmt.aprintf("%s.dSYM", p.path)
		if os.is_directory(source) {
			next := join_path(temp, "debug")
			old := join_path(temp, "previous")
			dest := fmt.aprintf("%s.dSYM", destination)
			if !copy_odin_symbols(source, next) {return false}
			had_old := os.rename(dest, old)
			if had_old != nil && had_old != .Not_Exist {return false}
			if os.rename(next, dest) != nil {
				if had_old == nil {os.rename(old, dest)}
				return false
			}
			if os.rename(staged, destination) != nil {
				os.rename(dest, next)
				if had_old == nil {os.rename(old, dest)}
				return false
			}
			return true
		}
	}
	return os.rename(staged, destination) == nil
}

@(private)
copy_odin_symbols :: proc(source, destination: string) -> bool {
	if os.make_directory(destination) != nil {return false}
	entries, err := os.read_directory_by_path(source, -1, context.allocator)
	if err != nil {return false}
	defer os.file_info_slice_delete(entries, context.allocator)
	for entry in entries {
		from, to := join_path(source, entry.name), join_path(destination, entry.name)
		#partial switch entry.type {
		case .Regular: if os.copy_file(to, from) != nil {return false}
		case .Directory: if !copy_odin_symbols(from, to) {return false}
		case: return false
		}
	}
	return true
}
