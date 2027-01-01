package reuse

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import rule "rule"

Work_Scan :: struct {
	root: string, // lifetime: the scan owns root, names and the guard.
	names: [dynamic]string,
	guard: File_Lock,
	allocator: mem.Allocator,
}

@(private)
Entry_Result :: enum {Failed, Gone, Found}

// lifetime: fault belongs to the caller. A previously listed name may already be gone.
@(private)
store_entry :: proc(path: string, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> (os.File_Info, Entry_Result) {
	info, errno := store_stat(path, allocator)
	if errno == STORE_NOENT {return {}, .Gone}
	if errno != 0 {
		set_program_fault(fault, "stat", path, errno)
		return {}, .Failed
	}
	return info, .Found
}

@(private)
store_names_delete :: proc(names: [dynamic]string, allocator: mem.Allocator) {
	#reverse for name in names {delete(name, allocator)}
	delete(names)
}

// lifetime: fault belongs to the caller. The returned scan owns the store lock.
work_scan :: proc(s: Program_Store, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> (Work_Scan, Program_Error) {
	if !program_directory(s.dir, fault) {return {}, .Io}
	guard, status := store_lock(s, allocator, fault)
	if status != .Locked {return {}, .Io}
	scan := Work_Scan{guard = guard, allocator = allocator}
	complete := false
	defer if !complete {work_scan_close(&scan)}
	root, err := strings.concatenate({s.dir, "/work"}, allocator)
	if err != nil {
		set_program_fault(fault, "allocate work path in", s.dir, STORE_NOMEM)
		return {}, .Out_Of_Memory
	}
	scan.root = root
	if !program_directory(root, fault) {return {}, .Io}
	names, errno := store_names(root, allocator)
	if errno != 0 {
		set_program_fault(fault, "list", root, errno)
		return {}, .Out_Of_Memory if errno == STORE_NOMEM else .Io
	}
	scan.names = names
	complete = true
	return scan, .None
}

// lifetime: scan belongs to the caller and is cleared after release.
work_scan_close :: proc(scan: ^Work_Scan) {
	store_names_delete(scan.names, scan.allocator)
	delete(scan.root, scan.allocator)
	file_unlock(&scan.guard)
	scan^ = {}
}

@(private)
program_mark :: proc(path: string, allocator: mem.Allocator, fault: ^Program_Fault) -> (bool, u64, Entry_Result) {
	info, errno := store_stat(path, allocator)
	if errno == STORE_NOENT {return false, 0, .Gone}
	if errno != 0 {
		set_program_fault(fault, "stat print mark", path, errno)
		return false, 0, .Failed
	}
	return info.type == .Regular, program_seconds(info.modification_time), .Found
}

// lifetime: scan and optional fault belong to the caller. This call consumes scan.
work_open :: proc(s: Program_Store, scan: ^Work_Scan, name: string, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> (Work, Program_Error) {
	defer work_scan_close(scan)
	for entry in scan.names {
		dir, dir_err := strings.concatenate({scan.root, "/", entry}, allocator)
		if dir_err != nil {
			set_program_fault(fault, "allocate work entry path in", scan.root, STORE_NOMEM)
			return {}, .Out_Of_Memory
		}
		defer delete(dir, allocator)
		info, found := store_entry(dir, allocator, fault)
		if found == .Failed {return {}, .Io}
		if found == .Gone || info.type != .Directory {continue}
		path, path_err := strings.concatenate({dir, "/lock"}, allocator)
		if path_err != nil {
			set_program_fault(fault, "allocate lock path in", dir, STORE_NOMEM)
			return {}, .Out_Of_Memory
		}
		defer delete(path, allocator)
		errno: i32
		lock, status := lock_fd(path, false, false, false, false, allocator, &errno)
		if status == .Busy {continue}
		defer file_unlock(&lock)
		if status == .Failed && errno != STORE_NOENT {
			set_program_fault(fault, "lock", path, errno)
			return {}, .Io
		}
		if strings.has_prefix(entry, "old.") {
			// A retired object has already passed its print-mark check.
			os.remove_all(dir)
			continue
		}
		mark, mark_err := strings.concatenate({dir, "/out/printed"}, allocator)
		if mark_err != nil {
			set_program_fault(fault, "allocate print mark path in", dir, STORE_NOMEM)
			return {}, .Out_Of_Memory
		}
		defer delete(mark, allocator)
		printed, at, mark_status := program_mark(mark, allocator, fault)
		if mark_status == .Failed {return {}, .Io}
		if rule.may_remove(false, printed, program_seconds(time.now()), at) {
			// A retired object or an abandoned compiler may leave files for a later cleanup.
			os.remove_all(dir)
		}
	}
	dir, dir_err := os.make_directory_temp(scan.root, fmt.tprintf("%d.", os.get_pid()), allocator)
	if dir_err != nil {
		set_program_fault(fault, "create work directory in", scan.root, store_errno(dir_err))
		return {}, .Io
	}
	work := Work{dir = dir, allocator = allocator}
	complete := false
	defer if !complete {work_discard(&work)}
	lock_path, path_err := strings.concatenate({dir, "/lock"}, allocator)
	if path_err != nil {
		set_program_fault(fault, "allocate lock path in", dir, STORE_NOMEM)
		return {}, .Out_Of_Memory
	}
	defer delete(lock_path, allocator)
	status: Lock_Result
	work.lock, status = program_lock(lock_path, false, false, true, allocator, fault)
	if status != .Locked {return {}, .Io}
	out, out_err := strings.concatenate({dir, "/out"}, allocator)
	if out_err != nil {
		set_program_fault(fault, "allocate output path in", dir, STORE_NOMEM)
		return {}, .Out_Of_Memory
	}
	defer delete(out, allocator)
	if !program_directory(out, fault) {return {}, .Io}
	program, program_err := strings.concatenate({out, "/", name}, allocator)
	if program_err != nil {
		set_program_fault(fault, "allocate program path in", out, STORE_NOMEM)
		return {}, .Out_Of_Memory
	}
	work.program = program
	complete = true
	return work, .None
}

// lifetime: fault belongs to the caller. The returned Work owns its directory.
work_begin :: proc(s: Program_Store, name: string, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> (Work, Program_Error) {
	scan, err := work_scan(s, allocator, fault)
	if err != .None {return {}, err}
	return work_open(s, &scan, name, allocator, fault)
}

// lifetime: w belongs to the caller and is cleared after release.
@(private)
work_release :: proc(w: ^Work) {
	if w.dir == "" {return}
	file_unlock(&w.lock)
	delete(w.program, w.allocator)
	delete(w.dir, w.allocator)
	w^ = {}
}

// lifetime: w belongs to the caller and is cleared after discard.
work_discard :: proc(w: ^Work) {
	if w.dir == "" {return}
	os.remove_all(w.dir)
	work_release(w)
}
