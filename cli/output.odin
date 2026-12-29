package main

import "core:mem"
import "core:os"
import "core:strings"

// Paths are absolute and owned by the current command allocator.
Output :: struct {
	dir, apalache: string,
	linked: bool,
	slot: Entry_Stat,
}

OUTPUT_ENV :: "RAVEN_OUTPUT_DIR"

// lifetime: the arena in main owns the remembered paths until dispatch returns.
command_arena: mem.Allocator
remembered_output: Output
output_exported, output_created: bool

output_policy :: proc(x: ^Attempt, project, root: string) -> (policy: Policy, ok: bool) {
	if root == "" {return policy_dir(x, project)}
	target := checkout_dir(x, project, root) or_return
	return Policy{target, true}, true
}

output_at :: proc(x: ^Attempt, project, dir: string, slot: Entry_Stat) -> (out: Output, ok: bool) {
	apalache := path_join(dir, "_apalache-out")
	if slot.kind == .Directory {
		paired := path_join(project, "_apalache-out")
		if usable, stat_ok := path_is_dir(x, paired); stat_ok && usable {
			apalache = resolve_path(x, paired, true) or_return
		} else if !stat_ok {
			return {}, false
		}
	}
	return Output{dir, apalache, slot.kind != .Missing, slot}, true
}

// Read-only lookup that follows an existing slot without applying policy to it.
find_output :: proc(x: ^Attempt, project_text: string) -> (out: Output, ok: bool) {
	project := resolve_path(x, project_text, true) or_return
	local := path_join(project, ".raven")
	slot, found := entry_mode(x, local) or_return
	if !found {
		policy := policy_dir(x, project) or_return
		return output_at(x, project, policy.target, slot)
	}
	dir := resolve_path(x, local, true) or_return
	if !(path_is_dir(x, dir) or_return) {return {}, raise_value(x, "expected a directory at ", local)}
	return output_at(x, project, dir, slot)
}

// Checks shared by direct output and legacy link preparation.
check_output_slot :: proc(x: ^Attempt, project: string, policy: Policy) -> (out: Output, ok: bool) {
	target := policy.target
	local := path_join(project, ".raven")
	if policy.explicit && (path_is_symlink(x, target) or_return) {
		return {}, destination_conflict(x, target)
	}
	slot, found := entry_mode(x, local) or_return
	if found && slot.kind == .Symlink {
		if !(path_is_dir(x, local) or_return) {return {}, placement_conflict(x, local, target)}
		if policy.explicit {
			directory := path_is_dir(x, target) or_return
			if !directory || !(same_file(x, local, target) or_return) {
				return {}, placement_conflict(x, local, target)
			}
		}
		target = resolve_path(x, local, false) or_return
		if path_is_relative_to(project, target) {
			return {}, raise_value(x, "invalid output topology: ", local, " resolves to ", target, "; expected a destination outside the checkout ancestry; inspect with raven home and raven builds path")
		}
	} else if found {
		if slot.kind != .Directory || policy.explicit {return {}, placement_conflict(x, local, target)}
		target = local
	}
	// The caller decides how to handle the paired slot.
	return Output{target, path_join(target, "_apalache-out"), found, slot}, true
}

check_output_topology :: proc(x: ^Attempt, project, target, root: string, migrate: bool) -> bool {
	for name in ([]string{".raven", "_apalache-out"}) {
		slot := path_join(project, name)
		if path_is_relative_to(target, slot) {
			if !migrate {return raise_value(x, ..traverses_slot_message(target, slot))}
			return raise_value(x, "invalid build root ", root if root != "" else "None")
		}
	}
	return true
}

// Read-only policy and placement checks, independent of the paired slot.
check_output :: proc(x: ^Attempt, project_text: string, root := "") -> (out: Output, ok: bool) {
	project := resolve_path(x, project_text, true) or_return
	policy := output_policy(x, project, root) or_return
	if path_is_relative_to(project, policy.target) {
		return {}, placement_conflict(x, policy.target, path_join(project, ".raven"), "invalid output topology: ")
	}
	checked := check_output_slot(x, project, policy) or_return
	if checked.slot.kind != .Directory {
		check_destination(x, checked.dir, destination_conflict) or_return
		check_output_topology(x, project, checked.dir, root, false) or_return
	}
	return output_at(x, project, checked.dir, checked.slot)
}

create_output :: proc(x: ^Attempt, fs: Fs_Ops, out: Output) -> bool {
	err := fs.mkdir(fs.data, out.dir)
	if is_missing_errno(err.errno) && path_parent(out.dir) != out.dir {
		make_parents(x, fs, path_parent(out.dir)) or_return
		err = fs.mkdir(fs.data, out.dir)
	}
	if err.kind != "" && !is_exists_errno(err.errno) {return raise(x, err)}
	info := entry_stat(x, out.dir, false) or_return
	return true if info.kind == .Directory else destination_conflict(x, out.dir)
}

remember_output :: proc(out: Output) {
	allocator := command_arena if command_arena.procedure != nil else context.allocator
	dir, dir_err := strings.clone(out.dir, allocator)
	if dir_err != nil {out_of_memory()}
	apalache, apalache_err := strings.clone(out.apalache, allocator)
	if apalache_err != nil {out_of_memory()}
	remembered_output = Output{dir, apalache, out.linked, out.slot}
}

use_output :: proc() -> (out: Output, code: int) {
	if remembered_output.dir != "" && output_created {return remembered_output, 0}
	x: Attempt
	chosen, ok := check_output(&x, ".")
	if !ok || !create_output(&x, system_fs_ops(), chosen) {return {}, output_setup_failed(x.err)}
	if err := os.set_env(OUTPUT_ENV, chosen.dir); err != nil {
		return {}, fail(EXIT_FAILURE, "cannot set %s: %v", OUTPUT_ENV, err)
	}
	remember_output(chosen)
	output_created = true
	output_exported = true
	return remembered_output, 0
}


follow_output :: proc() -> (out: Output, err: Text_Error) {
	x: Attempt
	chosen, ok := find_output(&x, ".")
	if !ok || !create_output(&x, system_fs_ops(), chosen) {return {}, x.err}
	return chosen, {}
}

export_output :: proc() {
	if output_exported {return}
	output_exported = true
	os.unset_env(OUTPUT_ENV)
	x: Attempt
	if out, ok := find_output(&x, "."); ok {
		if os.set_env(OUTPUT_ENV, out.dir) == nil {remember_output(out)}
	}
}

shown_path :: proc(out: Output, path: string) -> string {
	if !out.linked {return path}
	if path == out.dir {return ".raven"}
	prefix := join_path(out.dir, "")
	if strings.has_prefix(path, prefix) {return join_path(".raven", path[len(prefix):])}
	return path
}

names_slot :: proc(path: string) -> bool {
	if path == "" {return false}
	x: Attempt
	project := resolve_path(&x, ".", true) or_return
	prefix := ""
	text := py_path(path)
	root := path_root(text)
	prefix = text[:root]
	for part in strings.split(text[root:], "/") {
		if part == ".raven" || part == "_apalache-out" {
			parent := resolve_path(&x, prefix if prefix != "" else ".", false) or_return
			if parent == project && !path_lexists(path_join(project, part)) {return true}
		}
		prefix = join_path(prefix, part)
	}
	return false
}

link_for_operands :: proc(paths: ..string) -> int {
	for path in paths {
		if names_slot(path) {return build_paths("prepare")}
	}
	return 0
}

states_link :: proc(gitignore: string) -> bool {
	for line in strings.split(gitignore, "\n") {
		pattern := strings.trim_right(line, " \t\r")
		if strings.has_prefix(pattern, "**/") {
			pattern = pattern[3:]
		} else {
			pattern = strings.trim_prefix(pattern, "/")
		}
		if strings.trim_suffix(pattern, "/") == ".raven" {return true}
	}
	return false
}

unlink_slots :: proc(x: ^Attempt, fs: Fs_Ops, project_text: string, root := "") -> (removed: []string, ok: bool) {
	project := resolve_path(x, project_text, true) or_return
	names := [2]string{"_apalache-out", ".raven"}
	paths := [2]string{path_join(project, names[0]), path_join(project, names[1])}
	local := entry_stat(x, paths[1], false) or_return
	paired := entry_stat(x, paths[0], false) or_return
	if local.kind == .Missing && (paired.kind == .Missing || paired.kind == .Directory) {
		return nil, true
	}
	policy := output_policy(x, project, root) or_return
	destinations := [2]string{path_join(policy.target, names[0]), policy.target}
	slots := [2]Entry_Stat{paired, local}
	for slot, i in slots {
		path := paths[i]
		if slot.kind == .Missing {continue}
		if slot.kind != .Symlink {
			return nil, raise_value(x, "refusing to unlink ", path, "; run raven builds migrate first")
		}
		expected := destinations[i]
		directory := path_is_dir(x, path) or_return
		exists := path_exists(x, path) or_return
		target_dir := path_is_dir(x, expected) or_return
		actual := resolve_path(x, path, false) or_return
		matches := actual == expected && !exists
		if directory && target_dir {matches = same_file(x, path, expected) or_return}
		if !matches {
			return nil, raise_value(x, path, " points to ", actual, ", expected ", expected, "; set RAVEN_BUILD_ROOT or build-dir, or move the output")
		}
	}
	done := make([]string, len(names))
	count := 0
	for slot, i in slots {
		if slot.kind != .Symlink {continue}
		current, stat_ok := entry_stat(x, paths[i], false)
		if !stat_ok {return done[:count], false}
		same, known := same_identity(slot, current)
		if current.kind != .Symlink || (known && !same) {
			return done[:count], raise_value(x, "slot changed before unlink: ", paths[i])
		}
		if err := fs.unlink(fs.data, paths[i]); err.kind != "" {
			return done[:count], raise(x, err)
		}
		done[count] = names[i]
		count += 1
	}
	return done[:count], true
}
