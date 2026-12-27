#+build !windows
package main

// Faults injected into output setup and migration through Fs_Ops, over disposable
// trees. Each test keeps the name of the former tests/build_paths.py test it replaces.
// No test changes the environment or the working directory: tests run in parallel.

import "core:os"
import "core:strings"
import "core:testing"

Sandbox :: struct {
	base, root, project, local, paired, target: string,
}

// State of the injected calls of one test. lifetime: a local of the test, which outlives
// every prepare_paths call that uses it.
Faults :: struct {
	box:           Sandbox,
	cross:         bool,
	injected:      bool,
	matching:      bool,
	calls:         int,
	slot, other:   string,
	kind, victim:  string,
}

@(private = "file")
sandbox :: proc(t: ^testing.T, name := "one/same") -> (box: Sandbox) {
	temporary, err := os.make_directory_temp("", "build paths *", context.allocator)
	testing.expect(t, err == nil, "cannot make a temporary directory")
	x: Attempt
	box.base, _ = resolve_path(&x, temporary, true)
	box.root = path_join(box.base, "external volume")
	box.project = path_join(box.base, name)
	testing.expect_value(t, os.make_directory_all(box.project), nil)
	box.local = path_join(box.project, ".raven")
	box.paired = path_join(box.project, "_apalache-out")
	box.target, _ = checkout_dir(&x, box.project, box.root)
	testing.expect_value(t, x.err.kind, "")
	return
}

@(private = "file")
remove_sandbox :: proc(box: Sandbox) {
	os.remove_all(box.base)
}

@(private = "file")
put :: proc(t: ^testing.T, path, data: string, loc := #caller_location) {
	testing.expect(t, os.write_entire_file(path, data) == nil, path, loc = loc)
}

@(private = "file")
folder :: proc(t: ^testing.T, path: string, loc := #caller_location) {
	testing.expect(t, os.make_directory_all(path) == nil, path, loc = loc)
}

@(private = "file")
content :: proc(path: string) -> string {
	data, err := os.read_entire_file(path, context.allocator)
	return string(data) if err == nil else "<unreadable>"
}

@(private = "file")
kind_of_entry :: proc(path: string) -> Entry_Kind {
	info, errno := stat_entry(path, false)
	return info.kind if errno == 0 else .Missing
}

@(private = "file")
resolved :: proc(path: string) -> string {
	x: Attempt
	result, _ := resolve_path(&x, path, false)
	return result
}

@(private = "file")
entries :: proc(path: string) -> []string {
	names, _ := list_directory(path)
	return names
}

// The staging holders that remain in the project.
@(private = "file")
retained_holders :: proc(box: Sandbox) -> []string {
	found := make([dynamic]string)
	for name in entries(box.project) {
		if strings.has_prefix(name, ".move-") {append(&found, path_join(box.project, name))}
	}
	return found[:]
}

@(private = "file")
both_originals :: proc(t: ^testing.T, box: Sandbox) {
	for path in ([]string{box.local, box.paired}) {
		folder(t, path)
		put(t, path_join(path, "old"), path_name(path))
	}
}

@(private = "file")
injected_error :: proc(message: string, kind := "OSError") -> Text_Error {
	return Text_Error{kind = kind, message = message}
}

@(private = "file")
run_prepare :: proc(fs: Fs_Ops, box: Sandbox, migrate := false, root := "") -> (ok: bool, err: Text_Error) {
	x: Attempt
	ok = prepare_paths(&x, fs, box.project, migrate, root if root != "" else box.root)
	return ok, x.err
}

@(private = "file")
mentions :: proc(t: ^testing.T, err: Text_Error, details: []string, loc := #caller_location) {
	for detail in details {
		testing.expectf(t, strings.contains(err.message, detail), "%q lacks %q", err.message, detail, loc = loc)
	}
}

@(private = "file")
with_faults :: proc(state: ^Faults) -> Fs_Ops {
	fs := system_fs_ops()
	fs.data = state
	return fs
}

// A rename from a staging holder of the project to the output root.
@(private = "file")
leaves_project :: proc(box: Sandbox, source, destination: string) -> bool {
	return path_name(source) == "output" && path_parent(path_parent(source)) == box.project && path_is_relative_to(destination, box.root)
}

@(private = "file")
cross_device_rename :: proc(data: rawptr, source, destination: string) -> Text_Error {
	state := (^Faults)(data)
	if state.cross && leaves_project(state.box, source, destination) {
		state.calls += 1
		return Text_Error{kind = "OSError", message = "different device", errno = errno_cross_device()}
	}
	return rename_exclusive(source, destination)
}

// Fails the second link; with victim set, something appears there first.
@(private = "file")
second_link_fails :: proc(data: rawptr, target, path: string) -> Text_Error {
	state := (^Faults)(data)
	if path == state.box.paired {
		switch state.kind {
		case "occupy-slot":
			make_dir(path)
		case "occupy-created":
			_ = os.write_entire_file(path_join(state.victim, "sentinel"), "occupant")
		}
		return injected_error("second link failed")
	}
	return make_link(target, path)
}

@(test)
test_destination_arriving_after_preflight_diagnostic :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	state := Faults{box = box}
	fs := with_faults(&state)
	fs.before_link = proc(data: rawptr, path, target: string) {
		state := (^Faults)(data)
		if path == state.box.local {
			os.make_directory_all(path_parent(target))
			_ = os.write_entire_file(target, "keep")
		}
	}
	ok, err := run_prepare(fs, box)
	testing.expect(t, !ok)
	testing.expect_value(t, err.kind, "ValueError")
	mentions(t, err, {box.target, "file", "real directory", "raven home", "raven builds path"})
	testing.expect_value(t, content(box.target), "keep")
}

@(test)
test_destination_arrives_during_mkdir :: proc(t: ^testing.T) {
	for kind in ([]string{"symlink", "file", "directory"}) {
		box := sandbox(t)
		defer remove_sandbox(box)
		other := path_join(box.base, "other")
		folder(t, other)
		folder(t, box.root)
		state := Faults{box = box, kind = kind, other = other}
		fs := with_faults(&state)
		fs.mkdir = proc(data: rawptr, path: string) -> Text_Error {
			state := (^Faults)(data)
			if path == state.box.target && !state.injected {
				state.injected = true
				switch state.kind {
				case "symlink":
					make_link(state.other, path)
				case "file":
					_ = os.write_entire_file(path, "keep")
				case:
					make_dir(path)
				}
			}
			return make_dir(path)
		}
		ok, err := run_prepare(fs, box)
		testing.expect(t, state.injected)
		if kind == "directory" {
			testing.expectf(t, ok, "%s: %s", kind, err.message)
			continue
		}
		testing.expect(t, !ok)
		mentions(t, err, {box.target, "real directory", "raven home", "raven builds path"})
		testing.expect_value(t, kind_of_entry(box.local), Entry_Kind.Missing)
		testing.expect_value(t, kind_of_entry(box.paired), Entry_Kind.Missing)
		testing.expect_value(t, len(entries(other)), 0)
		if kind == "file" {
			testing.expect_value(t, content(box.target), "keep")
		} else {
			testing.expect_value(t, kind_of_entry(box.target), Entry_Kind.Symlink)
		}
	}
}

@(test)
test_peer_publication_at_each_slot :: proc(t: ^testing.T) {
	for name in ([]string{".raven", "_apalache-out"}) {
		for matching in ([]bool{true, false}) {
			box := sandbox(t)
			defer remove_sandbox(box)
			other := path_join(box.base, "other")
			folder(t, other)
			slot := path_join(box.project, name)
			state := Faults{box = box, slot = slot, other = other, matching = matching}
			fs := with_faults(&state)
			fs.symlink = proc(data: rawptr, target, path: string) -> Text_Error {
				state := (^Faults)(data)
				if path == state.slot && !state.injected {
					state.injected = true
					make_link(target if state.matching else state.other, path)
				}
				return make_link(target, path)
			}
			expected := box.target if name == ".raven" else path_join(box.target, "_apalache-out")
			ok, err := run_prepare(fs, box)
			testing.expect(t, state.injected)
			testing.expect_value(t, ok, matching)
			testing.expect_value(t, resolved(slot), expected if matching else other)
			if !matching {
				mentions(t, err, {slot, other, expected, "raven home", "raven builds path"})
				continue
			}
			testing.expect_value(t, resolved(box.local), box.target)
			testing.expect_value(t, resolved(box.paired), path_join(box.target, "_apalache-out"))
			testing.expect_value(t, kind_of_entry(box.local), Entry_Kind.Symlink)
			testing.expect_value(t, kind_of_entry(box.paired), Entry_Kind.Symlink)
			again, _ := run_prepare(system_fs_ops(), box)
			testing.expect(t, again)
		}
	}
}

@(test)
test_local_replaced_after_publication_is_rejected :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	state := Faults{box = box}
	fs := with_faults(&state)
	fs.after_link = proc(data: rawptr, path, target: string) {
		if path == (^Faults)(data).box.local {
			remove_file(path)
			make_dir(path)
		}
	}
	ok, err := run_prepare(fs, box)
	testing.expect(t, !ok)
	mentions(t, err, {box.local, box.target, "raven home", "raven builds path"})
	testing.expect_value(t, kind_of_entry(box.local), Entry_Kind.Directory)
}

@(test)
test_paired_destination_replaced_after_publication_is_rejected :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	replacement := path_join(box.root, "replacement")
	folder(t, replacement)
	state := Faults{box = box, other = replacement}
	fs := with_faults(&state)
	fs.after_link = proc(data: rawptr, path, target: string) {
		state := (^Faults)(data)
		if path == state.box.paired {
			remove_dir(target)
			make_link(state.other, target)
		}
	}
	ok, err := run_prepare(fs, box)
	testing.expect(t, !ok)
	paired_target := path_join(box.target, "_apalache-out")
	mentions(t, err, {paired_target, "real directory at the destination", "raven builds path"})
	testing.expect_value(t, kind_of_entry(paired_target), Entry_Kind.Symlink)
}

@(test)
test_entry_arriving_after_preflight_reports_conflict :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	state := Faults{box = box}
	fs := with_faults(&state)
	fs.before_link = proc(data: rawptr, path, target: string) {
		if path == (^Faults)(data).box.local {_ = os.write_entire_file(path, "keep")}
	}
	ok, err := run_prepare(fs, box)
	testing.expect(t, !ok)
	mentions(t, err, {box.local, "file", box.target, "raven home", "raven builds path"})
	testing.expect_value(t, content(box.local), "keep")
	testing.expect_value(t, kind_of_entry(box.target), Entry_Kind.Missing)
}

@(test)
test_cross_volume :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	for path in ([]string{box.local, box.paired}) {
		folder(t, path)
		put(t, path_join(path, "old"), path_name(path))
		testing.expect_value(t, make_link("old", path_join(path, "ref")).kind, "")
	}
	state := Faults{box = box, cross = true}
	fs := with_faults(&state)
	fs.rename_exclusive = cross_device_rename
	ok, _ := run_prepare(fs, box)
	testing.expect(t, !ok, "prepare without migrate must refuse local output")
	testing.expect_value(t, kind_of_entry(box.local), Entry_Kind.Directory)
	for _ in 0 ..< 2 {
		moved, err := run_prepare(fs, box, true)
		testing.expectf(t, moved, "%s", err.message)
	}
	for path in ([]string{box.local, box.paired}) {
		testing.expect_value(t, kind_of_entry(path), Entry_Kind.Symlink)
		testing.expect_value(t, kind_of_entry(path_join(path, "ref")), Entry_Kind.Symlink)
		testing.expect_value(t, content(path_join(path, "ref")), path_name(path))
	}
	testing.expect_value(t, state.calls, 2)
}

@(test)
test_second_link_failure_restores_pair :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	both_originals(t, box)
	state := Faults{box = box}
	fs := with_faults(&state)
	fs.symlink = second_link_fails
	ok, err := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	testing.expect_value(t, err.kind, "RuntimeError")
	mentions(t, err, {"second link failed"})
	for path in ([]string{box.local, box.paired}) {
		testing.expect_value(t, content(path_join(path, "old")), path_name(path))
	}
}

@(private = "file")
blocked_restoration :: proc(t: ^testing.T, cross: bool) {
	box := sandbox(t)
	defer remove_sandbox(box)
	both_originals(t, box)
	state := Faults{box = box, cross = cross, kind = "occupy-slot"}
	fs := with_faults(&state)
	fs.symlink = second_link_fails
	fs.rename_exclusive = cross_device_rename
	ok, err := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	mentions(t, err, {"original retained at"})
	testing.expect_value(t, len(entries(box.paired)), 0)
	testing.expect_value(t, content(path_join(box.local, "old")), ".raven")
	holders := retained_holders(box)
	testing.expect_value(t, len(holders), 1)
	if len(holders) != 1 {return}
	testing.expect_value(t, content(path_join(path_join(holders[0], "output"), "old")), "_apalache-out")
	mentions(t, err, {path_join(holders[0], "output")})
}

@(test)
test_blocked_restoration_reports_retained_original :: proc(t: ^testing.T) {
	blocked_restoration(t, false)
}

@(test)
test_cross_volume_blocked_restoration :: proc(t: ^testing.T) {
	blocked_restoration(t, true)
}

@(test)
test_second_directory_publication_failure_restores_pair :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	both_originals(t, box)
	state := Faults{box = box}
	fs := with_faults(&state)
	fs.rename_exclusive = proc(data: rawptr, source, destination: string) -> Text_Error {
		state := (^Faults)(data)
		if destination == path_join(state.box.target, "_apalache-out") {
			state.calls += 1
			return injected_error("second directory publication failed")
		}
		return rename_exclusive(source, destination)
	}
	ok, err := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	mentions(t, err, {"second directory publication failed"})
	testing.expect_value(t, state.calls, 1)
	for path in ([]string{box.local, box.paired}) {
		testing.expect_value(t, content(path_join(path, "old")), path_name(path))
	}
	testing.expect_value(t, kind_of_entry(box.target), Entry_Kind.Missing)
}

@(test)
test_occupied_destination_is_not_overwritten :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	folder(t, box.local)
	put(t, path_join(box.local, "old"), "original")
	state := Faults{box = box}
	fs := with_faults(&state)
	fs.rename_exclusive = proc(data: rawptr, source, destination: string) -> Text_Error {
		if destination == (^Faults)(data).box.target {make_dir(destination)}
		return rename_exclusive(source, destination)
	}
	ok, err := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	testing.expect_value(t, err.kind, "RuntimeError")
	testing.expect_value(t, content(path_join(box.local, "old")), "original")
	testing.expect_value(t, len(entries(box.target)), 0)
}

@(test)
test_nested_publication_collision_preserves_occupant :: proc(t: ^testing.T) {
	for cross in ([]bool{false, true}) {
		box := sandbox(t, "project")
		defer remove_sandbox(box)
		both_originals(t, box)
		state := Faults{box = box, cross = cross}
		fs := with_faults(&state)
		fs.rename_exclusive = proc(data: rawptr, source, destination: string) -> Text_Error {
			state := (^Faults)(data)
			if state.cross && leaves_project(state.box, source, destination) {
				state.calls += 1
				return Text_Error{kind = "OSError", message = "different device", errno = errno_cross_device()}
			}
			if destination == path_join(state.box.target, "_apalache-out") {
				make_dir(destination)
				_ = os.write_entire_file(path_join(destination, "sentinel"), "occupant")
			}
			return rename_exclusive(source, destination)
		}
		ok, err := run_prepare(fs, box, true)
		testing.expect(t, !ok)
		testing.expect_value(t, content(path_join(path_join(box.target, "_apalache-out"), "sentinel")), "occupant")
		mentions(t, err, {box.target})
		testing.expect_value(t, content(path_join(box.paired, "old")), "_apalache-out")
		if cross {
			testing.expect(t, state.calls > 0)
			testing.expect_value(t, content(path_join(box.local, "old")), ".raven")
		} else {
			testing.expect_value(t, content(path_join(box.target, "old")), ".raven")
		}
	}
}

@(test)
test_destination_creation_collision_preserves_directory :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	folder(t, box.local)
	put(t, path_join(box.local, "old"), "original")
	state := Faults{box = box}
	fs := with_faults(&state)
	fs.mkdir = proc(data: rawptr, path: string) -> Text_Error {
		if path == path_join((^Faults)(data).box.target, "_apalache-out") {make_dir(path)}
		return make_dir(path)
	}
	ok, err := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	testing.expect_value(t, err.kind, "RuntimeError")
	testing.expect_value(t, kind_of_entry(path_join(box.target, "_apalache-out")), Entry_Kind.Directory)
}

@(test)
test_copy_failure_preserves_original :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	folder(t, box.local)
	put(t, path_join(box.local, "old"), "original")
	put(t, path_join(box.local, "other"), "second")
	state := Faults{box = box, cross = true}
	fs := with_faults(&state)
	fs.rename_exclusive = cross_device_rename
	fs.copy_entry = proc(data: rawptr, source, destination: string) -> Text_Error {
		state := (^Faults)(data)
		if state.injected {return injected_error("copy failed")}
		state.injected = true
		return copy_artifact(source, destination)
	}
	ok, err := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	mentions(t, err, {"copy failed"})
	testing.expect_value(t, content(path_join(box.local, "old")), "original")
	testing.expect_value(t, content(path_join(box.local, "other")), "second")
	testing.expect_value(t, kind_of_entry(box.target), Entry_Kind.Missing)
}

@(test)
test_rollback_lookup_error_continues :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	both_originals(t, box)
	state := Faults{box = box}
	fs := with_faults(&state)
	fs.rename_exclusive = proc(data: rawptr, source, destination: string) -> Text_Error {
		if destination == path_join((^Faults)(data).box.target, "_apalache-out") {return injected_error("publication failed")}
		return rename_exclusive(source, destination)
	}
	fs.exists = proc(data: rawptr, path: string) -> (bool, Text_Error) {
		if path_name(path) == "output" && strings.has_prefix(path_name(path_parent(path)), ".move-") &&
		   content(path_join(path, "old")) == "_apalache-out" {
			return false, injected_error("lookup denied", "PermissionError")
		}
		x: Attempt
		found, ok := path_exists(&x, path)
		return found && ok, x.err
	}
	ok, err := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	mentions(t, err, {"lookup denied"})
	testing.expect_value(t, content(path_join(box.local, "old")), ".raven")
	holders := retained_holders(box)
	testing.expect_value(t, len(holders), 1)
	if len(holders) == 1 {mentions(t, err, {path_join(holders[0], "output")})}
}

@(test)
test_nested_retained_original_location :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	both_originals(t, box)
	state := Faults{box = box}
	fs := with_faults(&state)
	fs.symlink = second_link_fails
	fs.rename_exclusive = proc(data: rawptr, source, destination: string) -> Text_Error {
		if source == path_join((^Faults)(data).box.target, "_apalache-out") {return injected_error("rollback denied", "PermissionError")}
		return rename_exclusive(source, destination)
	}
	ok, err := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	retained := path_join(box.target, "_apalache-out")
	testing.expect_value(t, content(path_join(retained, "old")), "_apalache-out")
	mentions(t, err, {retained})
	testing.expect_value(t, content(path_join(box.target, "old")), ".raven")
}

@(test)
test_staging_cleanup_failure_unwinds_publication :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	folder(t, box.local)
	put(t, path_join(box.local, "old"), "original")
	state := Faults{box = box, cross = true}
	fs := with_faults(&state)
	fs.rename_exclusive = cross_device_rename
	fs.remove_tree = proc(data: rawptr, path: string) -> Text_Error {
		err := remove_tree(path)
		if strings.has_prefix(path_name(path), ".copy-") {return injected_error("cleanup failed")}
		return err
	}
	ok, err := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	mentions(t, err, {"cleanup failed"})
	testing.expect_value(t, content(path_join(box.local, "old")), "original")
	testing.expect_value(t, kind_of_entry(box.target), Entry_Kind.Missing)
}

@(test)
test_rollback_removes_created_pair_directory :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	folder(t, box.local)
	put(t, path_join(box.local, "old"), "original")
	state := Faults{box = box}
	fs := with_faults(&state)
	fs.symlink = second_link_fails
	ok, _ := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	names := entries(box.local)
	testing.expect(t, len(names) == 1 && names[0] == "old")
}

@(test)
test_failed_created_directory_removal_retains_parent :: proc(t: ^testing.T) {
	for cross in ([]bool{false, true}) {
		box := sandbox(t, "project")
		defer remove_sandbox(box)
		folder(t, box.local)
		put(t, path_join(box.local, "old"), "original")
		created := path_join(box.target, "_apalache-out")
		state := Faults{box = box, cross = cross, kind = "occupy-created", victim = created}
		fs := with_faults(&state)
		fs.symlink = second_link_fails
		fs.rename_exclusive = cross_device_rename
		ok, err := run_prepare(fs, box, true)
		testing.expect(t, !ok)
		testing.expect_value(t, content(path_join(created, "sentinel")), "occupant")
		testing.expect_value(t, content(path_join(box.target, "old")), "original")
		mentions(t, err, {strings.concatenate({"created directory retained at ", created}), strings.concatenate({"retained at ", box.target})})
		if cross {
			testing.expect(t, state.calls > 0)
			testing.expect_value(t, content(path_join(box.local, "old")), "original")
		} else {
			testing.expect_value(t, kind_of_entry(box.local), Entry_Kind.Missing)
		}
	}
}

@(test)
test_preflight_scan_and_parent_obstruction :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	folder(t, box.local)
	put(t, path_join(box.local, "old"), "original")
	fs := system_fs_ops()
	fs.list_dir = proc(data: rawptr, path: string) -> ([]string, Text_Error) {
		return nil, injected_error("scan denied", "PermissionError")
	}
	ok, err := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	testing.expect_value(t, err.kind, "PermissionError")
	put(t, box.root, "blocker")
	ok, err = run_prepare(system_fs_ops(), box, true)
	testing.expect(t, !ok)
	testing.expect_value(t, err.kind, "ValueError")
	testing.expect_value(t, content(path_join(box.local, "old")), "original")
}

@(test)
test_cross_volume_rollback_removes_copies :: proc(t: ^testing.T) {
	box := sandbox(t)
	defer remove_sandbox(box)
	both_originals(t, box)
	state := Faults{box = box, cross = true}
	fs := with_faults(&state)
	fs.symlink = second_link_fails
	fs.rename_exclusive = cross_device_rename
	ok, _ := run_prepare(fs, box, true)
	testing.expect(t, !ok)
	testing.expect_value(t, state.calls, 2)
	testing.expect_value(t, kind_of_entry(box.target), Entry_Kind.Missing)
	testing.expect_value(t, content(path_join(box.paired, "old")), "_apalache-out")
	moved, err := run_prepare(system_fs_ops(), box, true)
	testing.expectf(t, moved, "%s", err.message)
}

// Every file system call of a migration fails once, in turn, over three layouts. Each
// original is then still readable at its slot, or the message names what was retained.
@(test)
test_every_migration_call_failing_keeps_the_originals :: proc(t: ^testing.T) {
	for layout in ([]string{"local", "pair", "pair across volumes"}) {
		for fail_at := 1; ; fail_at += 1 {
			box := sandbox(t)
			defer remove_sandbox(box)
			folder(t, box.local)
			put(t, path_join(box.local, "old"), ".raven")
			if layout != "local" {
				folder(t, box.paired)
				put(t, path_join(box.paired, "old"), "_apalache-out")
			}
			state := Faults{box = box, cross = layout == "pair across volumes", calls = fail_at}
			fs := counting_faults(&state)
			ok, err := run_prepare(fs, box, true)
			if !state.injected {
				testing.expectf(t, ok, "%s: %s", layout, err.message)
				testing.expect(t, fail_at > 8)
				break
			}
			originals := []string{".raven", "_apalache-out"}
			for name in originals[:1 if layout == "local" else 2] {
				slot := path_join(path_join(box.project, name), "old")
				if content(slot) == name {continue}
				testing.expectf(t, !ok && (strings.contains(err.message, "retained at") || retained_in_place(box, name)),
					"%s, call %d: %s is lost: %s", layout, fail_at, name, err.message)
			}
		}
	}
}

// The original is at its destination, where the failure happened after the move.
@(private = "file")
retained_in_place :: proc(box: Sandbox, name: string) -> bool {
	destination := box.target if name == ".raven" else path_join(box.target, "_apalache-out")
	if content(path_join(destination, "old")) == name {return true}
	for holder in retained_holders(box) {
		if content(path_join(path_join(holder, "output"), "old")) == name {return true}
	}
	return false
}

// calls counts down to the one failing call.
@(private = "file")
fails_now :: proc(state: ^Faults) -> bool {
	state.calls -= 1
	if state.calls != 0 {return false}
	state.injected = true
	return true
}

@(private = "file")
counting_faults :: proc(state: ^Faults) -> Fs_Ops {
	fs := with_faults(state)
	fs.rename_exclusive = proc(data: rawptr, source, destination: string) -> Text_Error {
		state := (^Faults)(data)
		if fails_now(state) {return injected_error("injected")}
		if state.cross && leaves_project(state.box, source, destination) {
			return Text_Error{kind = "OSError", message = "different device", errno = errno_cross_device()}
		}
		return rename_exclusive(source, destination)
	}
	fs.symlink = proc(data: rawptr, target, path: string) -> Text_Error {
		return injected_error("injected") if fails_now((^Faults)(data)) else make_link(target, path)
	}
	fs.mkdir = proc(data: rawptr, path: string) -> Text_Error {
		return injected_error("injected") if fails_now((^Faults)(data)) else make_dir(path)
	}
	fs.rmdir = proc(data: rawptr, path: string) -> Text_Error {
		return injected_error("injected") if fails_now((^Faults)(data)) else remove_dir(path)
	}
	fs.unlink = proc(data: rawptr, path: string) -> Text_Error {
		return injected_error("injected") if fails_now((^Faults)(data)) else remove_file(path)
	}
	fs.list_dir = proc(data: rawptr, path: string) -> ([]string, Text_Error) {
		if fails_now((^Faults)(data)) {return nil, injected_error("injected")}
		return list_directory(path)
	}
	fs.copy_entry = proc(data: rawptr, source, destination: string) -> Text_Error {
		return injected_error("injected") if fails_now((^Faults)(data)) else copy_artifact(source, destination)
	}
	fs.remove_tree = proc(data: rawptr, path: string) -> Text_Error {
		return injected_error("injected") if fails_now((^Faults)(data)) else remove_tree(path)
	}
	fs.exists = proc(data: rawptr, path: string) -> (bool, Text_Error) {
		if fails_now((^Faults)(data)) {return false, injected_error("injected")}
		x: Attempt
		found, ok := path_exists(&x, path)
		return found && ok, x.err
	}
	return fs
}
