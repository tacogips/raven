package main

// Per-checkout storage without changing Raven's relative paths: the policy that names
// the output directory, the two links and the read only queries.

import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strings"

// System calls a test must make fail.
Fs_Ops :: struct {
	data:             rawptr, // lifetime: owned by the caller of prepare_paths, outlives the call
	rename_exclusive: proc(data: rawptr, source, destination: string) -> Text_Error,
	symlink:          proc(data: rawptr, target, path: string) -> Text_Error,
	mkdir:            proc(data: rawptr, path: string) -> Text_Error,
	rmdir:            proc(data: rawptr, path: string) -> Text_Error,
	unlink:           proc(data: rawptr, path: string) -> Text_Error,
	list_dir:         proc(data: rawptr, path: string) -> ([]string, Text_Error),
	copy_entry:       proc(data: rawptr, source, destination: string) -> Text_Error,
	remove_tree:      proc(data: rawptr, path: string) -> Text_Error,
	exists:           proc(data: rawptr, path: string) -> (bool, Text_Error),
	pending_signal:   proc(data: rawptr) -> bool,
	before_link:      proc(data: rawptr, path, target: string), // nil outside tests
	after_link:       proc(data: rawptr, path, target: string), // nil outside tests
}

// SLUG-DIGEST below root: the digest is of the resolved path bytes.
checkout_dir :: proc(x: ^Attempt, project, root: string) -> (result: string, ok: bool) {
	resolved := resolve_path(x, project, true) or_return
	name := path_name(resolved)
	slug := strings.builder_make()
	replaced := false
	for c in transmute([]byte)name {
		if is_word_byte(c) || c == '.' || c == '-' {
			strings.write_byte(&slug, c)
			replaced = false
		} else if !replaced {
			strings.write_byte(&slug, '-')
			replaced = true
		}
	}
	short := strings.to_string(slug)
	if len(short) > 64 {short = short[:64]}
	short = strings.trim(short, ".-")
	if short == "" {short = "project"}
	hasher: sha2.Context_256
	sha2.init_256(&hasher)
	sha2.update(&hasher, transmute([]byte)resolved)
	digest: [sha2.DIGEST_SIZE_256]byte
	sha2.final(&hasher, digest[:])
	hex := strings.builder_make()
	for b in digest[:8] {fmt.sbprintf(&hex, "%02x", b)}
	expanded := expand_user(x, py_path(root)) or_return
	base := resolve_path(x, expanded, false) or_return
	return path_join(base, strings.concatenate({short, "-", strings.to_string(hex)})), true
}

Policy :: struct {
	target:   string,
	explicit: bool,
}

// Resolve the user policy without loading code or settings from the workspace.
policy_dir :: proc(x: ^Attempt, project: string) -> (policy: Policy, ok: bool) {
	if override := os.get_env_alloc("RAVEN_BUILD_ROOT", context.allocator); override != "" {
		target := checkout_dir(x, project, override) or_return
		return Policy{target, true}, true
	}
	home_text, known := expand_user_text("~")
	if home_text == "~" || !known {
		return {}, raise(x, Text_Error{kind = "RuntimeError", message = "Could not determine home directory."})
	}
	home := py_path(home_text)
	config_home := os.get_env_alloc("XDG_CONFIG_HOME", context.allocator)
	base := py_path(config_home) if config_home != "" else path_join(home, ".config")
	config := path_join(base, "raven/config.toml")
	fallback := checkout_dir(x, project, path_join(home, ".builds/raven")) or_return
	is_file := path_is_file(x, config) or_return
	if !is_file {return Policy{fallback, false}, true}
	data, read_err := read_file(config)
	if read_err.kind != "" {return {}, raise(x, read_err)}
	text, decode_err := decode_utf8_strict(data)
	if decode_err.kind != "" {return {}, raise(x, decode_err)}
	value, state, toml_err := toml_build_dir(text)
	if toml_err.kind != "" {return {}, raise(x, toml_err)}
	switch state {
	case .Not_A_Table:
		return {}, raise_value(x, config, ": expected a [build] table")
	case .Absent:
		return Policy{fallback, false}, true
	case .Present:
	}
	pattern, is_string := value.(string)
	if !is_string || strip_unicode(pattern) == "" {
		return {}, raise_value(x, config, ": expected a nonempty build.build-dir string")
	}
	leaf_name := path_name(fallback)
	dash := strings.last_index_byte(leaf_name, '-')
	name, digest := leaf_name[:dash], leaf_name[dash + 1:]
	// Only the leaf is templated. A parent alone retains automatic isolation.
	path := expand_user(x, py_path(pattern)) or_return
	climbs := false
	for part in strings.split(path, "/") {
		if part == ".." {climbs = true}
	}
	if !path_is_absolute(path) || climbs {
		return {}, raise_value(x, config, ": build-dir must be absolute or start with ~/")
	}
	if !strings.contains_any(pattern, "{}") {
		target := checkout_dir(x, project, path) or_return
		return Policy{target, true}, true
	}
	leaf, _ := strings.replace_all(path_name(path), "{workspace-name}", name)
	leaf, _ = strings.replace_all(leaf, "{workspace-path-hash}", digest)
	parent := path_parent(path)
	if !strings.contains(path_name(path), "{workspace-path-hash}") || strings.contains_any(path_join(parent, leaf), "{}") {
		return {}, raise_value(x, config, ": use a workspace-path-hash in the final directory name")
	}
	resolved := resolve_path(x, parent, false) or_return
	return Policy{path_join(resolved, leaf), true}, true
}

// The current output location, without preparing or migrating it.
active_home :: proc(x: ^Attempt, project: string) -> (result: string, ok: bool) {
	resolved := resolve_path(x, project, true) or_return
	local := path_join(resolved, ".raven")
	_, found := entry_mode(x, local) or_return
	if !found {
		policy := policy_dir(x, project) or_return
		return policy.target, true
	}
	home := resolve_path(x, local, true) or_return
	is_dir := path_is_dir(x, home) or_return
	if !is_dir {return "", raise_value(x, "expected a directory at ", local)}
	return home, true
}

placement_conflict :: proc(x: ^Attempt, path, expected: string, reason := "") -> bool {
	info, found := entry_mode(x, path) or_return
	actual := "entry disappeared"
	if found {
		#partial switch info.kind {
		case .Symlink:
			target, errno := read_link(path)
			if errno != 0 {return raise(x, os_error(errno, path))}
			actual = strings.concatenate({"symlink to ", target})
		case .Directory:
			actual = "directory"
		case .Regular:
			actual = "file"
		case:
			actual = "existing entry"
		}
	}
	return raise_value(x, reason, path, " (", actual, ") conflicts with expected output ", expected, "; inspect with raven home and raven builds path. Stop writers and use raven builds migrate for a local directory; inspect and resolve conflicting links manually.")
}

destination_conflict :: proc(x: ^Attempt, path: string) -> bool {
	return placement_conflict(x, path, path, "expected a real directory at the destination; ")
}

// Path.mkdir(parents=True, exist_ok=True)
make_parents :: proc(x: ^Attempt, fs: Fs_Ops, path: string) -> bool {
	err := fs.mkdir(fs.data, path)
	if err.kind == "" {return true}
	if is_missing_errno(err.errno) && path_parent(path) != path {
		make_parents(x, fs, path_parent(path)) or_return
		err = fs.mkdir(fs.data, path)
		if err.kind == "" {return true}
	}
	is_dir := path_is_dir(x, path) or_return
	return true if is_dir else raise(x, err)
}

// Publish one validated directory and tolerate a concurrent identical prepare.
link_output :: proc(x: ^Attempt, fs: Fs_Ops, path, target: string) -> bool {
	if fs.before_link != nil {fs.before_link(fs.data, path, target)}
	defer if fs.after_link != nil {fs.after_link(fs.data, path, target)}
	if path_lexists(path) {
		link := path_is_symlink(x, path) or_return
		directory := link && (path_is_dir(x, path) or_return)
		target_dir := directory && (path_is_dir(x, target) or_return)
		same := target_dir && (same_file(x, path, target) or_return)
		if !same {return placement_conflict(x, path, target)}
		return true
	}
	make_parents(x, fs, path_parent(target)) or_return
	if err := fs.mkdir(fs.data, target); err.kind != "" && !is_exists_errno(err.errno) {
		return raise(x, err)
	}
	link := path_is_symlink(x, target) or_return
	directory := !link && (path_is_dir(x, target) or_return)
	if !directory {return destination_conflict(x, target)}
	if err := fs.symlink(fs.data, target, path); err.kind != "" {
		if !is_exists_errno(err.errno) {return raise(x, err)}
		is_link := path_is_symlink(x, path) or_return
		is_dir := is_link && (path_is_dir(x, path) or_return)
		same := is_dir && (same_file(x, path, target) or_return)
		if !same {return placement_conflict(x, path, target)}
	}
	return true
}

traverses_slot_message :: proc(target, slot: string) -> []string {
	parts := make([dynamic]string)
	append(&parts, "invalid output topology: configured destination ", target, " traverses checkout slot ", slot, "; choose a destination outside that slot; inspect with raven home and raven builds path")
	return parts[:]
}

// Links .raven and _apalache-out to the output directory, or with migrate moves the
// existing output there. root is the build root of a test; "" asks the policy.
prepare_paths :: proc(x: ^Attempt, fs: Fs_Ops, project_text: string, migrate: bool, root := "") -> bool {
	project := resolve_path(x, project_text, true) or_return
	policy: Policy
	if root != "" {
		target := checkout_dir(x, project, root) or_return
		policy = Policy{target, true}
	} else {
		policy = policy_dir(x, project) or_return
	}
	target, explicit := policy.target, policy.explicit
	local := path_join(project, ".raven")
	paired := path_join(project, "_apalache-out")
	if target == project || path_is_relative_to(project, target) {
		if !migrate {return placement_conflict(x, target, local, "invalid output topology: ")}
		return raise_value(x, "invalid output topology: ", target, " contains the checkout")
	}
	target_paired := path_join(target, "_apalache-out")
	if migrate {migrate_preflight(x, local, paired, target) or_return}
	if !migrate {
		if explicit {
			link := path_is_symlink(x, target) or_return
			if link {return destination_conflict(x, target)}
		}
		local_info, local_found := entry_mode(x, local) or_return
		if local_found && local_info.kind == .Symlink {
			is_dir := path_is_dir(x, local) or_return
			if !is_dir {return placement_conflict(x, local, target)}
			if explicit {
				target_dir := path_is_dir(x, target) or_return
				same := target_dir && (same_file(x, local, target) or_return)
				if !same {return placement_conflict(x, local, target)}
			}
			target = resolve_path(x, local, false) or_return
			target_paired = path_join(target, "_apalache-out")
			if target == project || path_is_relative_to(project, target) {
				return raise_value(x, "invalid output topology: ", local, " resolves to ", target, "; expected a destination outside the checkout ancestry; inspect with raven home and raven builds path")
			}
		} else if local_found {
			if local_info.kind != .Directory || explicit {return placement_conflict(x, local, target)}
			_, paired_found := entry_mode(x, paired) or_return
			if paired_found {
				is_dir := path_is_dir(x, paired) or_return
				if !is_dir {return placement_conflict(x, paired, paired, "expected a usable directory at the paired entry; ")}
			}
			return true
		}
		paired_info, paired_found := entry_mode(x, paired) or_return
		if paired_found && paired_info.kind == .Symlink {
			is_dir := path_is_dir(x, paired) or_return
			target_dir := is_dir && (path_is_dir(x, target_paired) or_return)
			same := target_dir && (same_file(x, paired, target_paired) or_return)
			if !same {return placement_conflict(x, paired, target_paired)}
		} else if paired_found {
			return placement_conflict(x, paired, target_paired)
		}
		for dest in ([]string{target, target_paired}) {
			check_destination(x, dest, destination_conflict) or_return
		}
	}
	for name in ([]string{".raven", "_apalache-out"}) {
		slot := path_join(project, name)
		if path_is_relative_to(target, slot) {
			if !migrate {return raise_value(x, ..traverses_slot_message(target, slot))}
			return raise_value(x, "invalid build root ", root if root != "" else "None")
		}
	}
	if migrate {return migrate_pair(x, fs, local, paired, target)}
	link_output(x, fs, local, target) or_return
	link_output(x, fs, paired, target_paired) or_return
	pairs := [2][2]string{{local, target}, {paired, target_paired}}
	for pair in pairs {
		path, expected := pair[0], pair[1]
		expected_link := path_is_symlink(x, expected) or_return
		expected_dir := !expected_link && (path_is_dir(x, expected) or_return)
		if !expected_dir {return destination_conflict(x, expected)}
		is_link := path_is_symlink(x, path) or_return
		is_dir := is_link && (path_is_dir(x, path) or_return)
		same := is_dir && (same_file(x, path, expected) or_return)
		if !same {return placement_conflict(x, path, expected)}
	}
	return true
}

// A symlink or a non-directory is not a destination.
check_destination :: proc(x: ^Attempt, dest: string, refuse: proc(x: ^Attempt, path: string) -> bool) -> bool {
	link := path_is_symlink(x, dest) or_return
	if link {return refuse(x, dest)}
	exists := path_exists(x, dest) or_return
	if exists {
		is_dir := path_is_dir(x, dest) or_return
		if !is_dir {return refuse(x, dest)}
	}
	return true
}

migrate_preflight :: proc(x: ^Attempt, local, paired, target: string) -> bool {
	ancestor := target
	for {
		if path_lexists(ancestor) {
			is_dir := path_is_dir(x, ancestor) or_return
			if !is_dir {return raise_value(x, "obstructed output path: ", ancestor)}
		}
		parent := path_parent(ancestor)
		if parent == ancestor {break}
		ancestor = parent
	}
	target_paired := path_join(target, "_apalache-out")
	for dest in ([]string{target, target_paired}) {
		check_destination(x, dest, proc(x: ^Attempt, path: string) -> bool {
			return raise_value(x, "expected an output directory at ", path)
		}) or_return
	}
	carried := path_join(local, "_apalache-out")
	local_is_dir := path_is_dir(x, local) or_return
	local_is_link := path_is_symlink(x, local) or_return
	if local_is_dir && !local_is_link && path_lexists(carried) {
		is_dir := path_is_dir(x, carried) or_return
		is_link := is_dir && (path_is_symlink(x, carried) or_return)
		if !is_dir || is_link {return raise_value(x, "invalid carried output at ", carried)}
	}
	// Reject an invalid paired entry before moving either output.
	paired_is_link := path_is_symlink(x, paired) or_return
	if paired_is_link {
		is_dir := path_is_dir(x, paired) or_return
		if !is_dir {return raise_value(x, paired, " is a broken link or does not point to a directory")}
		expected_dir := path_is_dir(x, target_paired) or_return
		same := expected_dir && (same_file(x, paired, target_paired) or_return)
		if !same {
			resolved := resolve_path(x, paired, false) or_return
			return raise_value(x, paired, " points to ", resolved, ", expected ", target_paired, "; inspect before migration")
		}
	} else {
		exists := path_exists(x, paired) or_return
		if exists {
			is_dir := path_is_dir(x, paired) or_return
			if !is_dir {return raise_value(x, "refusing to replace ", paired)}
		}
	}
	if path_lexists(local) && !local_is_link && !local_is_dir {
		return raise_value(x, "refusing to replace ", local)
	}
	if local_is_link {
		target_dir := local_is_dir && (path_is_dir(x, target) or_return)
		same := target_dir && (same_file(x, local, target) or_return)
		if !same {return raise_value(x, local, " conflicts with expected output ", target, "; inspect before migration")}
	}
	local_exists := path_exists(x, local) or_return
	if local_exists && !local_is_link {
		exists := path_exists(x, target) or_return
		if exists {return raise_value(x, "refusing occupied migration destination ", target)}
	}
	paired_exists := path_exists(x, paired) or_return
	if paired_exists && !paired_is_link {
		exists := path_exists(x, target_paired) or_return
		if exists {return raise_value(x, "refusing occupied migration destination ", target_paired)}
	}
	if local_is_dir && !local_is_link && paired_exists && path_lexists(carried) {
		return raise_value(x, "refusing to merge paired output with output carried inside .raven")
	}
	return true
}

output_setup_failed :: proc(err: Text_Error) -> int {
	write_stderr(strings.concatenate({"Raven output setup failed: ", err.message, "\n"}))
	return EXIT_FAILURE
}

// raven home, builds path, builds prepare and builds migrate.
build_paths :: proc(action: string, project := ".") -> int {
	x: Attempt
	path := py_path(project)
	switch action {
	case "home":
		home, ok := active_home(&x, path)
		if !ok {return output_setup_failed(x.err)}
		os.write_string(os.stdout, strings.concatenate({home, "\n"}))
		return 0
	case "path":
		policy, ok := policy_dir(&x, path)
		if !ok {return output_setup_failed(x.err)}
		os.write_string(os.stdout, strings.concatenate({policy.target, "\n"}))
		return 0
	case "prepare":
		if !prepare_paths(&x, system_fs_ops(), path, false) {return output_setup_failed(x.err)}
		return 0
	case "migrate":
		// INT, TERM and HUP wait until the move is complete or rolled back.
		code := 0
		guard := migration_guard()
		if !prepare_paths(&x, system_fs_ops(), path, true) {code = output_setup_failed(x.err)}
		migration_release(guard)
		return code
	}
	return fail(EXIT_USAGE, BUILDS_ACTIONS)
}
