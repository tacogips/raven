#+build !windows
package main

// Moves existing local output to its destination, and restores it on any failure.

import "core:fmt"
import "core:strings"
import "core:sys/posix"

Migration_Backup :: struct {
	source, dest, backup, holder: string,
}

Migration_Published :: struct {
	dest, backup: string,
	copied:       bool,
}

Migration :: struct {
	fs:         Fs_Ops,
	backups:    [dynamic]Migration_Backup,
	links:      [dynamic]string,
	created:    [dynamic]string,
	published:  [dynamic]Migration_Published,
	obstructed: [dynamic]string,
}

INTERRUPTED :: "KeyboardInterrupt"

migration_guard :: proc() -> posix.sigset_t {
	return block_signals()
}

migration_release :: proc(old: posix.sigset_t) {
	restore_signals(old)
}

// A pending signal is a failure between two steps, so the rollback runs first.
interrupted :: proc(x: ^Attempt, m: ^Migration) -> bool {
	if !m.fs.pending_signal(m.fs.data) {return true}
	return raise(x, Text_Error{kind = INTERRUPTED})
}

// Refuse sockets and devices before anything moves; links are not followed.
scan_tree :: proc(x: ^Attempt, fs: Fs_Ops, directory: string) -> bool {
	Scanned :: struct {
		path:  string,
		kind:  Entry_Kind,
		errno: int,
	}
	names, err := fs.list_dir(fs.data, directory)
	if err.kind != "" {return raise(x, err)}
	subdirectories := make([dynamic]Scanned)
	others := make([dynamic]Scanned)
	for name in names {
		entry := path_join(directory, name)
		info, errno := stat_entry(entry, false)
		item := Scanned{entry, info.kind, errno}
		if errno == 0 && info.kind == .Directory {
			append(&subdirectories, item)
		} else {
			append(&others, item)
		}
	}
	for list in ([][dynamic]Scanned{subdirectories, others}) {
		for item in list {
			if item.errno != 0 {return raise(x, os_error(item.errno, item.path))}
			if item.kind == .Other || item.kind == .Missing {
				return raise_value(x, "cannot migrate active socket or device: ", item.path)
			}
		}
	}
	for item in subdirectories {scan_tree(x, fs, item.path) or_return}
	return true
}

Copy_Failure :: struct {
	source, destination, message: string,
}

// shutil.copytree(symlinks=True): the failures of single entries are collected; a
// refused entry or an unlistable top directory stops at once.
copy_tree_entries :: proc(fs: Fs_Ops, source, destination: string, failures: ^[dynamic]Copy_Failure) -> Text_Error {
	names, list_err := fs.list_dir(fs.data, source)
	if list_err.kind != "" {return list_err}
	if errno := make_tree(destination); errno != 0 {return os_error(errno, destination)}
	for name in names {
		from := path_join(source, name)
		to := path_join(destination, name)
		info, errno := stat_entry(from, false)
		failure: Text_Error
		switch {
		case errno != 0:
			failure = os_error(errno, from)
		case info.kind == .Symlink:
			target, link_errno := read_link(from)
			if link_errno != 0 {
				failure = os_error(link_errno, from)
			} else {
				failure = fs.symlink(fs.data, target, to)
				if failure.kind == "" {failure = copy_metadata(from, to, false)}
			}
		case info.kind == .Directory:
			failure = copy_tree_entries(fs, from, to, failures)
		case:
			failure = fs.copy_entry(fs.data, from, to)
		}
		if failure.kind == "" {continue}
		if failure.kind == "ValueError" || failure.kind == INTERRUPTED {return failure}
		append(failures, Copy_Failure{from, to, failure.message})
	}
	if err := copy_metadata(source, destination, true); err.kind != "" {
		append(failures, Copy_Failure{source, destination, err.message})
	}
	return {}
}

// The failures as str(shutil.Error).
copy_tree :: proc(fs: Fs_Ops, source, destination: string) -> Text_Error {
	failures := make([dynamic]Copy_Failure)
	if err := copy_tree_entries(fs, source, destination, &failures); err.kind != "" {return err}
	if len(failures) == 0 {return {}}
	items := make([]string, len(failures))
	for f, i in failures {
		items[i] = strings.concatenate({"(", py_repr(f.source), ", ", py_repr(f.destination), ", ", py_repr(f.message), ")"})
	}
	return Text_Error{kind = "Error", message = strings.concatenate({"[", strings.join(items, ", "), "]"})}
}

// os.makedirs without exist_ok
make_tree :: proc(path: string) -> int {
	err := make_dir(path)
	if err.kind != "" && is_missing_errno(err.errno) && path_parent(path) != path {
		if code := make_tree(path_parent(path)); code != 0 && !is_exists_errno(code) {return code}
		err = make_dir(path)
	}
	return err.errno
}

stash_original :: proc(x: ^Attempt, m: ^Migration, source, dest: string) -> bool {
	holder: string
	for attempt := 0; ; attempt += 1 {
		holder = path_join(path_parent(source), strings.concatenate({".move-", random_suffix()}))
		err := m.fs.mkdir(m.fs.data, holder)
		if err.kind == "" {break}
		if !is_exists_errno(err.errno) || attempt > 1000 {return raise(x, err)}
	}
	backup := path_join(holder, "output")
	if err := m.fs.rename_exclusive(m.fs.data, source, backup); err.kind != "" {
		if removal := m.fs.rmdir(m.fs.data, holder); removal.kind != "" {return raise(x, removal)}
		return raise(x, err)
	}
	append(&m.backups, Migration_Backup{source, dest, backup, holder})
	return true
}

publish_backup :: proc(x: ^Attempt, m: ^Migration, b: Migration_Backup) -> bool {
	make_parents(x, m.fs, path_parent(b.dest)) or_return
	err := m.fs.rename_exclusive(m.fs.data, b.backup, b.dest)
	if err.kind == "" {
		append(&m.published, Migration_Published{b.dest, b.backup, false})
		return true
	}
	if err.errno != errno_cross_device() {
		if path_lexists(b.dest) {append(&m.obstructed, b.dest)}
		return raise(x, err)
	}
	staging: string
	for attempt := 0; ; attempt += 1 {
		staging = path_join(path_parent(b.dest), strings.concatenate({".copy-", random_suffix()}))
		made := m.fs.mkdir(m.fs.data, staging)
		if made.kind == "" {break}
		if !is_exists_errno(made.errno) || attempt > 1000 {return raise(x, made)}
	}
	staged := path_join(staging, "output")
	failure := copy_tree(m.fs, b.backup, staged)
	if failure.kind == "" {
		failure = m.fs.rename_exclusive(m.fs.data, staged, b.dest)
		if failure.kind == "" {
			append(&m.published, Migration_Published{b.dest, b.backup, true})
		} else if path_lexists(b.dest) {
			append(&m.obstructed, b.dest)
		}
	}
	// The staging directory goes on every path; its failure replaces the other one.
	if removal := m.fs.remove_tree(m.fs.data, staging); removal.kind != "" {failure = removal}
	return true if failure.kind == "" else raise(x, failure)
}

migrate_forward :: proc(x: ^Attempt, m: ^Migration, slots: [2][2]string) -> bool {
	// Reserve rollback bookkeeping before touching the filesystem so recording a move cannot fail.
	reserve(&m.backups, len(slots))
	reserve(&m.published, len(slots))
	reserve(&m.created, len(slots))
	reserve(&m.links, len(slots))
	reserve(&m.obstructed, len(slots))
	// Stash both originals before publishing either link.
	for slot in slots {
		source, dest := slot[0], slot[1]
		interrupted(x, m) or_return
		is_dir := path_is_dir(x, source) or_return
		is_link := is_dir && (path_is_symlink(x, source) or_return)
		if is_dir && !is_link {stash_original(x, m, source, dest) or_return}
	}
	for b in m.backups {
		interrupted(x, m) or_return
		publish_backup(x, m, b) or_return
	}
	for slot in slots {
		source, dest := slot[0], slot[1]
		interrupted(x, m) or_return
		is_link := path_is_symlink(x, source) or_return
		if is_link {continue}
		exists, exists_err := m.fs.exists(m.fs.data, dest)
		if exists_err.kind != "" {return raise(x, exists_err)}
		if !exists {
			make_parents(x, m.fs, path_parent(dest)) or_return
			if err := m.fs.mkdir(m.fs.data, dest); err.kind != "" {
				if is_exists_errno(err.errno) {append(&m.obstructed, dest)}
				return raise(x, err)
			}
			append(&m.created, dest)
		}
		if err := m.fs.symlink(m.fs.data, dest, source); err.kind != "" {return raise(x, err)}
		append(&m.links, source)
	}
	for slot in slots {
		source, dest := slot[0], slot[1]
		is_link := path_is_symlink(x, source) or_return
		is_dir := is_link && (path_is_dir(x, source) or_return)
		same := is_dir && (same_file(x, source, dest) or_return)
		if !same {return raise_value(x, source, " does not point to expected output ", dest)}
	}
	return interrupted(x, m)
}

// Undoes what was done, keeps whatever cannot be undone and names it.
rollback :: proc(m: ^Migration) -> []string {
	problems := make([dynamic]string)
	#reverse for link in m.links {
		if err := m.fs.unlink(m.fs.data, link); err.kind != "" {append(&problems, err.message)}
	}
	retained := make([dynamic]string)
	append(&retained, ..m.obstructed[:])
	#reverse for directory in m.created {
		if err := m.fs.rmdir(m.fs.data, directory); err.kind != "" {
			append(&problems, strings.concatenate({"created directory retained at ", directory, ": ", err.message}))
			append(&retained, directory)
		}
	}
	for path in m.obstructed {append(&problems, strings.concatenate({"occupied destination retained at ", path}))}
	#reverse for item in m.published {
		inside := false
		for path in retained {
			if path_is_relative_to(path, item.dest) {inside = true}
		}
		if inside {
			append(&problems, strings.concatenate({"original retained at ", item.dest, ": contains retained output"}))
			append(&retained, item.dest)
			continue
		}
		if item.copied {
			if err := m.fs.remove_tree(m.fs.data, item.dest); err.kind != "" {
				append(&problems, strings.concatenate({"copy retained at ", item.dest, ": ", err.message}))
				append(&retained, item.dest)
			}
		} else {
			if err := m.fs.rename_exclusive(m.fs.data, item.dest, item.backup); err.kind != "" {
				append(&problems, strings.concatenate({"original retained at ", item.dest, ": ", err.message}))
				append(&retained, item.dest)
			}
		}
	}
	#reverse for b in m.backups {
		present, err := m.fs.exists(m.fs.data, b.backup)
		if err.kind != "" {
			append(&problems, strings.concatenate({"original may be retained at ", b.backup, " or ", b.dest, ": ", err.message}))
			present = false
		}
		if present {
			if moved := m.fs.rename_exclusive(m.fs.data, b.backup, b.source); moved.kind != "" {
				append(&problems, strings.concatenate({"original retained at ", b.backup, ": ", moved.message}))
			}
		}
		holder_present, holder_err := m.fs.exists(m.fs.data, b.holder)
		if holder_err.kind == "" && holder_present {
			names, list_err := m.fs.list_dir(m.fs.data, b.holder)
			holder_err = list_err
			if list_err.kind == "" && len(names) == 0 {holder_err = m.fs.rmdir(m.fs.data, b.holder)}
		}
		if holder_err.kind != "" {
			append(&problems, strings.concatenate({"holder retained at ", b.holder, ": ", holder_err.message}))
		}
	}
	return problems[:]
}

migrate_pair :: proc(x: ^Attempt, fs: Fs_Ops, local, paired, target: string) -> bool {
	slots := [2][2]string{{local, target}, {paired, path_join(target, "_apalache-out")}}
	// Do not follow links in the tree, and never open a FIFO.
	for slot in slots {
		source := slot[0]
		is_dir := path_is_dir(x, source) or_return
		is_link := is_dir && (path_is_symlink(x, source) or_return)
		if is_dir && !is_link {scan_tree(x, fs, source) or_return}
	}
	m := new(Migration)
	m.fs = fs
	if !migrate_forward(x, m, slots) {
		cause := x.err
		problems := rollback(m)
		x.err = Text_Error{kind = "RuntimeError", message = fmt.aprintf("migration failed: %s; %s", cause.message, strings.join(problems, "; "))}
		return false
	}
	for b in m.backups {
		present, err := m.fs.exists(m.fs.data, b.backup)
		if err.kind != "" {return raise(x, err)}
		if present {
			if removal := m.fs.remove_tree(m.fs.data, b.backup); removal.kind != "" {return raise(x, removal)}
		}
		if removal := m.fs.rmdir(m.fs.data, b.holder); removal.kind != "" {return raise(x, removal)}
	}
	return true
}
