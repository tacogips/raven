package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

VEIL_YEAR :: 365 * 24 * time.Hour
VEIL_CACHE_FUTURE :: 10 * VEIL_YEAR
VEIL_CACHE_TICK :: #config(RAVEN_VEIL_CACHE_TICK, 20)
VEIL_BYTE_GB :: 1_000_000_000

Veil_Cached :: struct {
	path: string,
	used: time.Time,
	size: i64,
}

veil_checker_name :: proc(name: string) -> bool {
	if len(name) != 16 {return false}
	for c in transmute([]byte)name {
		if !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f') {return false}
	}
	return true
}

veil_workspace_name :: proc(name: string) -> bool {
	return strings.has_prefix(name, "workspace-") && veil_checker_name(name[len("workspace-"):])
}

veil_directory_error :: proc(path: string, err: os.Error, problem: ^string) {
	if err == nil || err == .Not_Exist {return}
	if problem == nil {
		fmt.eprintfln("raven: warning: cannot inspect Veil directory %s: %s", path, os.error_string(err))
	} else if problem^ == "" {
		problem^ = fmt.aprintf("cannot inspect Veil directory %s: %s", path, os.error_string(err))
	}
}

veil_scan_directory :: proc(path: string, problem: ^string) -> bool {
	info, err := os.lstat(path, context.allocator)
	veil_directory_error(path, err, problem)
	return err == nil && info.type == .Directory
}

veil_entries :: proc(path: string, problem: ^string = nil) -> []os.File_Info {
	items, err := os.read_directory_by_path(path, -1, context.allocator)
	veil_directory_error(path, err, problem)
	return items
}

veil_bytes :: proc(root: string, problem: ^string = nil) -> i64 {
	size: i64
	for item in veil_entries(root, problem) {
		#partial switch item.type {
		case .Regular: size += item.size
		case .Directory: size += veil_bytes(join_path(root, item.name), problem)
		case:
		}
	}
	return size
}

veil_workspaces :: proc(home: string, problem: ^string = nil) -> []string {
	root := join_path(home, "veil")
	if !veil_scan_directory(home, problem) || !veil_scan_directory(root, problem) {return nil}
	workspaces := make([dynamic]string)
	for info in veil_entries(root, problem) {
		if info.type == .Directory && veil_workspace_name(info.name) {
			append(&workspaces, join_path(root, info.name))
		}
	}
	return workspaces[:]
}

veil_cache_dates :: proc(home: string, now: time.Time, measure: bool, problem: ^string = nil) -> []Veil_Cached {
	items := make([dynamic]Veil_Cached)
	for workspace in veil_workspaces(home, problem) {
		lake := join_path(workspace, ".lake")
		dir := join_path(lake, "quint_checkers")
		if !veil_scan_directory(lake, problem) || !veil_scan_directory(dir, problem) {continue}
		for info in veil_entries(dir, problem) {
			if !veil_checker_name(info.name) {continue}
			path := join_path(dir, info.name)
			if info.type != .Directory {
				if measure {append(&items, Veil_Cached{path, info.modification_time, info.size if info.type == .Regular else 0})}
				continue
			}
			used := info.modification_time
			held := time.diff(now, used) >= 5*VEIL_YEAR
			if held {used = time.time_add(used, -VEIL_CACHE_FUTURE)}
			if measure {
				if time.diff(now, used) > 0 {used = now}
				append(&items, Veil_Cached{path, used, veil_bytes(path, problem)})
			} else if !held || time.diff(now, used) > 0 {
				// Leave a margin at the hold threshold so time passing cannot
				// make an already shifted timestamp look unshifted again.
				if time.diff(used, now) > 4*VEIL_YEAR {used = time.time_add(now, -4*VEIL_YEAR)}
				if time.diff(now, used) > 0 {used = now}
				ahead := time.time_add(used, VEIL_CACHE_FUTURE)
				if err := os.change_times(path, info.access_time, ahead); err != nil && os.exists(path) {
					fmt.eprintfln("raven: warning: cannot hold Veil checker %s: %v", path, err)
				}
			}
		}
	}
	return items[:]
}

veil_cache_victims :: proc(items: []Veil_Cached, now: time.Time, limit: i64) -> []Veil_Cached {
	slice.sort_by(items, proc(a, b: Veil_Cached) -> bool {
		if a.used == b.used {return a.path < b.path}
		return time.diff(a.used, b.used) > 0
	})
	bytes: i64
	for item in items {bytes += item.size}
	count := 0
	for item in items {
		if bytes <= limit || time.diff(item.used, now) < 10*time.Minute {break}
		bytes -= item.size
		count += 1
	}
	return items[:count]
}

veil_size :: proc(settings: Veil_Settings) {
	now := time.now()
	checkers := veil_cache_dates(settings.home, now, true)
	bytes: i64
	for checker in checkers {bytes += checker.size}
	fmt.printfln("installation %.2f GB, %d checkers %.2f GB, limit %d GB",
		f64(max(0, veil_bytes(settings.home)-bytes))/VEIL_BYTE_GB, len(checkers), f64(bytes)/VEIL_BYTE_GB, settings.cache_gb)
}

veil_remove_tree :: proc(path: string) -> bool {
	if err := os.remove_all(path); err != nil && err != .Not_Exist {
		fail(EXIT_FAILURE, "cannot remove %s: %v", path, err)
		return false
	}
	return true
}

veil_evict :: proc(path: string) -> bool {
	lake := dirname(dirname(path))
	park := join_path(lake, strings.concatenate({"raven-trash.", basename(path)}))
	if !veil_remove_tree(park) {return false}
	if os.rename(path, park) == nil {return veil_remove_tree(park)}
	// A full volume can also refuse a rename. Free the executable first so
	// an interruption leaves no runnable checker in a partially deleted entry.
	if veil_real_directory(path) && !veil_remove_tree(join_path(path, "checker")) {return false}
	return veil_remove_tree(path)
}

veil_leftovers :: proc(base, prefix, suffix: string, now: time.Time, all: bool, problem: ^string) -> bool {
	ok := true
	if !veil_scan_directory(base, problem) {return ok}
	for info in veil_entries(base, problem) {
		if !strings.has_prefix(info.name, prefix) || !strings.has_suffix(info.name, suffix) {continue}
		if all || time.diff(info.modification_time, now) >= time.Hour {
			ok = veil_remove_tree(join_path(base, info.name)) && ok
		}
	}
	return ok
}

// Check each ancestor without following links. The leaf itself may be a
// symlink, in which case remove_all unlinks it.
veil_remove_workspace_entry :: proc(workspace, directory: string, problem: ^string) -> bool {
	parent := workspace
	for component in strings.split(dirname(directory), "/") {
		parent = join_path(parent, component)
		if !veil_scan_directory(parent, problem) {return true}
	}
	return veil_remove_tree(join_path(parent, basename(directory)))
}

veil_prune :: proc(settings: Veil_Settings, all: bool) -> bool {
	now := time.now()
	ok := true
	problem: string
	defer if problem != "" {
		fmt.eprintfln("raven: %s%s", "" if all else "warning: ", problem)
	}
	checkers := veil_cache_dates(settings.home, now, true, &problem)
	// Eviction needs a complete size scan.
	if problem != "" {return false}
	victims := checkers if all else veil_cache_victims(checkers, now, i64(settings.cache_gb)*VEIL_BYTE_GB)
	for item in victims {ok = veil_evict(item.path) && ok}
	for workspace in veil_workspaces(settings.home, &problem) {
		lake := join_path(workspace, ".lake")
		ok = veil_leftovers(workspace, "QuintVerify_", ".lean", now, all, &problem) && ok
		if !veil_scan_directory(lake, &problem) {continue}
		ok = veil_leftovers(join_path(lake, "model_checker_builds"), "QuintVerify_", "", now, all, &problem) && ok
		ok = veil_leftovers(join_path(lake, "quint_checkers"), "installing-", "", now, all, &problem) && ok
		ok = veil_leftovers(join_path(lake, "model_checkers"), ".QuintVerify_", ".tmp", now, all, &problem) && ok
		ok = veil_leftovers(lake, "raven-trash.", "", now, all, &problem) && ok
		if all {
			for directory in ([]string{"Quint/Cache", ".lake/build/lib/lean/Quint/Cache", ".lake/build/ir/Quint/Cache"}) {
				ok = veil_remove_workspace_entry(workspace, directory, &problem) && ok
			}
		}
	}
	return ok && problem == ""
}
