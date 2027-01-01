package reuse

import "core:fmt"
import "core:math/rand"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import rule "rule"

Program_Error :: enum {None, Io, Out_Of_Memory, Full}
Lock_Result :: enum {Failed, Busy, Locked}
Removal :: enum {Failed, Missing, In_Use, Removed}
File_Lock :: distinct i32

Program_Store :: struct {
	dir: string, // lifetime: the caller owns the directory path.
	limit: u64,
	origin: string, // lifetime: borrowed checkout path
	soft: bool,
}
Program :: struct {
	path: string, // lifetime: Program owns the path and lock.
	product: rule.Product,
	lock: File_Lock,
	allocator: mem.Allocator,
	private: Work, // lifetime: owned until close or a successful print mark.
}
Work :: struct {
	dir, program: string, // lifetime: Work owns the paths, directory and lock.
	lock: File_Lock,
	allocator: mem.Allocator,
}

Program_Fault :: struct {
	operation: string, // lifetime: a string literal.
	path: [1024]byte,
	path_len: int,
	errno: i32,
}

// lifetime: the returned view borrows f.
fault_path :: proc(f: ^Program_Fault) -> string {
	return string(f.path[:f.path_len])
}

// lifetime: fault, if supplied, belongs to the caller. The path is copied before cleanup.
@(private)
set_program_fault :: proc(fault: ^Program_Fault, operation, path: string, errno: i32) {
	if fault == nil {return}
	fault.operation = operation
	fault.path_len = copy(fault.path[:], path)
	fault.errno = errno
}

@(private)
store_lock :: proc(s: Program_Store, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> (File_Lock, Lock_Result) {
	return program_named_lock(s, "store", true, allocator, fault)
}

@(private)
program_named_lock :: proc(s: Program_Store, name: string, wait: bool, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> (File_Lock, Lock_Result) {
	dir, err := strings.concatenate({s.dir, "/locks"}, allocator)
	if err != nil {
		set_program_fault(fault, "allocate lock directory path for", s.dir, STORE_NOMEM)
		return 0, .Failed
	}
	defer delete(dir, allocator)
	if !program_directory(dir, fault) {return 0, .Failed}
	path, path_err := strings.concatenate({dir, "/", name}, allocator)
	if path_err != nil {
		set_program_fault(fault, "allocate lock path in", dir, STORE_NOMEM)
		return 0, .Failed
	}
	defer delete(path, allocator)
	return program_lock(path, false, wait, true, allocator, fault)
}

@(private)
program_directory :: proc(path: string, fault: ^Program_Fault = nil) -> bool {
	err := os.make_directory_all(path)
	if err != nil && err != .Exist {
		set_program_fault(fault, "create directory", path, store_errno(err))
		return false
	}
	info, status := store_entry(path, context.temp_allocator, fault)
	if status != .Found {
		if status == .Gone {set_program_fault(fault, "stat", path, STORE_NOENT)}
		return false
	}
	if info.type != .Directory {
		set_program_fault(fault, "open directory", path, STORE_NOTDIR)
		return false
	}
	return true
}

@(private)
program_is_directory :: proc(path: string, allocator: mem.Allocator) -> bool {
	info, status := store_entry(path, allocator)
	return status == .Found && info.type == .Directory
}

@(private)
program_lock :: proc(path: string, shared, wait, create: bool, allocator: mem.Allocator, fault: ^Program_Fault) -> (File_Lock, Lock_Result) {
	errno: i32
	lock, status := lock_fd(path, shared, wait, create, false, allocator, &errno)
	if status != .Locked {set_program_fault(fault, "lock", path, errno)}
	return lock, status
}

key_lock :: proc(s: Program_Store, key: rule.Digest, wait: bool, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> (File_Lock, Lock_Result) {
	if !program_directory(s.dir, fault) {return 0, .Failed}
	wire := hex_digest(key)
	return program_named_lock(s, string(wire[:3]), wait, allocator, fault)
}

program_inherit :: proc(p: Program) -> bool {
	return lock_inherit(p.lock) && (p.private.dir == "" || lock_inherit(p.private.lock))
}

// lifetime: p belongs to the caller and is cleared after its owned resources are released.
program_close :: proc(p: ^Program) {
	work_discard(&p.private)
	file_unlock(&p.lock)
	delete(p.path, p.allocator)
	p^ = {}
}

@(private)
object_path :: proc(s: Program_Store, digest: rule.Digest, suffix: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	wire := hex_digest(digest)
	return strings.concatenate({s.dir, "/objects/", string(wire[:]), suffix}, allocator)
}

@(private)
program_locate :: proc(s: Program_Store, fresh: bool, now: rule.Inputs, name: string, allocator: mem.Allocator, max_size := max(u64)) -> (Program, rule.Record, bool) {
	if fresh || !now.known {return {}, {}, false}
	record, named := store_lookup_program(Store{dir = s.dir, origin = s.origin}, now.key, allocator)
	if !rule.may_reuse(fresh, now, record) || named.size == 0 || named.size > max_size {return {}, {}, false}
	suffix, err := strings.concatenate({"/", name}, allocator)
	if err != nil {return {}, {}, false}
	defer delete(suffix, allocator)
	dir, dir_err := object_path(s, named.digest, "", allocator)
	if dir_err != nil {return {}, {}, false}
	defer delete(dir, allocator)
	objects, _ := os.split_path(dir)
	if !program_is_directory(objects, allocator) || !program_is_directory(dir, allocator) {return {}, {}, false}
	path, path_err := object_path(s, named.digest, suffix, allocator)
	if path_err != nil {return {}, {}, false}
	lock, result := lock_fd(path, true, true, false, false, allocator)
	p := Program{path = path, product = named, lock = lock, allocator = allocator}
	if result != .Locked || !program_executable(lock) {
		program_close(&p)
		return {}, {}, false
	}
	return p, record, true
}

program_open :: proc(s: Program_Store, fresh: bool, now: rule.Inputs, name: string, allocator: mem.Allocator, max_size := max(u64), touch := true) -> (Program, bool) {
	p, record, ok := program_locate(s, fresh, now, name, allocator, max_size)
	if !ok {return {}, false}
	if !rule.may_reuse_program(fresh, now, record, p.product, program_product(p.lock, name)) ||
	   (touch && !program_touch(p.lock)) {
		program_close(&p)
		return {}, false
	}
	return p, true
}

program_present :: proc(s: Program_Store, fresh: bool, now: rule.Inputs, name: string, allocator: mem.Allocator, max_size := max(u64)) -> bool {
	p, _, ok := program_locate(s, fresh, now, name, allocator, max_size)
	if !ok {return false}
	defer program_close(&p)
	return program_size(p.lock) == p.product.size
}

// lifetime: bytes belong to allocator and are exactly those whose digest was checked.
program_read :: proc(s: Program_Store, fresh: bool, now: rule.Inputs, name: string, allocator: mem.Allocator, max_size := max(u64)) -> ([]byte, bool) {
	p, record, ok := program_locate(s, fresh, now, name, allocator, max_size)
	if !ok {return nil, false}
	defer program_close(&p)
	named := p.product
	if named.size > u64(max(int)) || named.size != program_size(p.lock) {return nil, false}
	bytes, err := make([]byte, int(named.size), allocator)
	if err != nil {return nil, false}
	found := program_bytes(p.lock, name, bytes)
	if !rule.may_reuse_program(fresh, now, record, named, found) ||
	   !program_touch(p.lock) {
		delete(bytes, allocator)
		return nil, false
	}
	return bytes, true
}

// lifetime: p and optional fault belong to the caller. A marked private directory is left to the next scan.
program_printed :: proc(p: ^Program, fault: ^Program_Fault = nil) -> Program_Error {
	dir, _ := os.split_path(p.path)
	path, err := strings.concatenate({dir, "/printed"}, p.allocator)
	if err != nil {
		set_program_fault(fault, "allocate print mark path in", dir, STORE_NOMEM)
		return .Out_Of_Memory
	}
	defer delete(path, p.allocator)
	mark, status := program_lock(path, false, true, true, p.allocator, fault)
	if status != .Locked {return .Io}
	defer file_unlock(&mark)
	errno: i32
	if !program_touch(mark, &errno) {
		set_program_fault(fault, "touch", path, errno)
		return .Io
	}
	work_release(&p.private)
	return .None
}

@(private)
Object_Entry :: struct {
	path: string, // lifetime: owned by the scan.
	size: u64,
	at: time.Time,
	removable: bool,
	lock: File_Lock,
}

@(private)
program_tree_size :: proc(path: string, allocator: mem.Allocator, fault: ^Program_Fault = nil, depth := 0) -> (u64, time.Time, Entry_Result) {
	if depth > 128 {
		set_program_fault(fault, "size directory tree", path, STORE_OVERFLOW)
		return 0, {}, .Failed
	}
	names, errno := store_names(path, allocator)
	if errno == STORE_NOENT {return 0, {}, .Gone}
	if errno != 0 {
		set_program_fault(fault, "list", path, errno)
		return 0, {}, .Failed
	}
	defer store_names_delete(names, allocator)
	total: u64
	last_use: time.Time
	for name in names {
		child, err := strings.concatenate({path, "/", name}, allocator)
		if err != nil {
			set_program_fault(fault, "allocate entry path in", path, STORE_NOMEM)
			return 0, {}, .Failed
		}
		defer delete(child, allocator)
		info, status := store_entry(child, allocator, fault)
		if status == .Failed {return 0, {}, .Failed}
		if status == .Gone {continue}
		size: u64
		if info.type == .Directory {
			size, _, status = program_tree_size(child, allocator, fault, depth+1)
			if status == .Failed {return 0, {}, .Failed}
		} else if info.type == .Regular {
			if info.size < 0 {
				set_program_fault(fault, "size", child, STORE_OVERFLOW)
				return 0, {}, .Failed
			}
			size = u64(info.size)
			if name != "printed" && time.diff(last_use, info.modification_time) > 0 {
				last_use = info.modification_time
			}
		}
		if size > max(u64)-total {
			set_program_fault(fault, "size directory tree", path, STORE_OVERFLOW)
			return 0, {}, .Failed
		}
		total += size
	}
	return total, last_use, .Found
}

@(private)
program_seconds :: proc(at: time.Time) -> u64 {
	return u64(max(i64(0), time.to_unix_seconds(at)))
}

@(private)
inspect_object :: proc(path: string, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> (Object_Entry, Entry_Result) {
	info, found := store_entry(path, allocator, fault)
	if found != .Found {return {}, found}
	if info.type != .Directory {
		set_program_fault(fault, "open directory", path, STORE_NOTDIR)
		return {}, .Failed
	}
	names, errno := store_names(path, allocator)
	if errno == STORE_NOENT {return {}, .Gone}
	if errno != 0 {
		set_program_fault(fault, "list", path, errno)
		return {}, .Failed
	}
	defer store_names_delete(names, allocator)
	candidate := Object_Entry{path = path}
	complete := false
	defer if !complete {file_unlock(&candidate.lock)}
	held := false
	for name in names {
		if name == "printed" {continue}
		file, path_err := strings.concatenate({path, "/", name}, allocator)
		if path_err != nil {
			set_program_fault(fault, "allocate entry path in", path, STORE_NOMEM)
			return {}, .Failed
		}
		defer delete(file, allocator)
		initial, entry := store_entry(file, allocator, fault)
		if entry == .Failed {return {}, .Failed}
		if entry == .Gone || initial.type != .Regular {continue}
		if candidate.lock != 0 {held = true; break}
		status: Lock_Result
		candidate.lock, status = lock_fd(file, false, false, false, false, allocator, &errno)
		if status == .Busy {held = true; break}
		if status != .Locked {
			if errno == STORE_NOENT {continue}
			set_program_fault(fault, "lock", file, errno)
			return {}, .Failed
		}
		// program_open can finish touching this file between the size scan and the lock.
		last_use, time_errno := program_last_use(candidate.lock)
		if time_errno != 0 {
			set_program_fault(fault, "stat", file, time_errno)
			return {}, .Failed
		}
		candidate.at = last_use
	}
	mark, alloc_err := strings.concatenate({path, "/printed"}, allocator)
	if alloc_err != nil {
		set_program_fault(fault, "allocate print mark path in", path, STORE_NOMEM)
		return {}, .Failed
	}
	defer delete(mark, allocator)
	printed, printed_at, mark_status := program_mark(mark, allocator, fault)
	if mark_status == .Failed {return {}, .Failed}
	_, present := store_entry(path, allocator, fault)
	if present != .Found {return {}, present}
	candidate.removable = rule.may_remove(held, printed, program_seconds(time.now()), printed_at)
	complete = true
	return candidate, .Found
}

@(private)
retire_object :: proc(s: Program_Store, path: string, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> Entry_Result {
	grave, err := strings.concatenate({s.dir, "/work/old.", fmt.tprintf("%016x", rand.uint64())}, allocator)
	if err != nil {
		set_program_fault(fault, "allocate retirement path for", path, STORE_NOMEM)
		return .Failed
	}
	defer delete(grave, allocator)
	errno := store_rename(path, grave, allocator)
	if errno == STORE_NOENT {
		// ENOENT can also mean the destination parent is gone.
		_, status := store_entry(path, allocator, fault)
		if status != .Found {return status}
	}
	if errno != 0 {
		set_program_fault(fault, "rename for eviction", path, errno)
		return .Failed
	}
	os.remove_all(grave)
	return .Found
}

program_remove :: proc(s: Program_Store, digest: rule.Digest, allocator: mem.Allocator) -> Removal {
	guard, status := store_lock(s, allocator)
	if status != .Locked {return .Failed}
	defer file_unlock(&guard)
	path, err := object_path(s, digest, "", allocator)
	if err != nil {return .Failed}
	defer delete(path, allocator)
	entry, found := inspect_object(path, allocator)
	if found == .Gone {return .Missing}
	if found != .Found {return .Failed}
	defer file_unlock(&entry.lock)
	if !entry.removable {return .In_Use}
	removed := retire_object(s, path, allocator)
	return .Removed if removed == .Found else .Missing if removed == .Gone else .Failed
}

@(private)
// lifetime: usage and fault, if supplied, belong to the caller.
make_room :: proc(s: Program_Store, objects, replacing, keeping: string, size: u64, allocator: mem.Allocator, usage: ^u64, roomy := false, fault: ^Program_Fault = nil) -> Program_Error {
	names, errno := store_names(objects, allocator)
	if errno != 0 {
		set_program_fault(fault, "list", objects, errno)
		return .Out_Of_Memory if errno == STORE_NOMEM else .Io
	}
	defer store_names_delete(names, allocator)
	entries, alloc_err := make([]Object_Entry, len(names), allocator)
	if alloc_err != nil {
		set_program_fault(fault, "allocate object list for", objects, STORE_NOMEM)
		return .Out_Of_Memory
	}
	defer delete(entries, allocator)
	count := 0
	defer for &entry in entries[:count] {
		file_unlock(&entry.lock)
		delete(entry.path, allocator)
	}
	used: u64
	replacement := -1
	for name in names {
		path, path_err := strings.concatenate({objects, "/", name}, allocator)
		if path_err != nil {
			set_program_fault(fault, "allocate object path in", objects, STORE_NOMEM)
			return .Out_Of_Memory
		}
		owned := true
		defer if owned {delete(path, allocator)}
		info, found := store_entry(path, allocator, fault)
		if found == .Failed {return .Io}
		if found == .Gone || info.type != .Directory {continue}
		size_on_disk, at, sized := program_tree_size(path, allocator, fault)
		if sized == .Gone {continue}
		if sized == .Failed {return .Io}
		if size_on_disk > max(u64)-used {
			set_program_fault(fault, "size store", objects, STORE_OVERFLOW)
			return .Io
		}
		used += size_on_disk
		if path == replacing {replacement = count}
		entries[count] = {path = path, size = size_on_disk, at = at}
		count += 1
		owned = false
	}
	if usage != nil {usage^ = used}
	if replacement >= 0 {
		entry := &entries[replacement] // lifetime: entries is a fixed slice owned by this scan.
		held, found := inspect_object(entry.path, allocator, fault)
		if found == .Failed {return .Io}
		entry.lock, entry.removable = held.lock, held.removable
		if found == .Found && !entry.removable {return .Full}
		used -= entry.size
	}
	if replacement < 0 && rule.fits(used, size, s.limit) {return .None}
	slice.sort_by(entries[:count], proc(a, b: Object_Entry) -> bool {
		delta := time.diff(a.at, b.at)
		if delta != 0 {return delta > 0}
		return a.path < b.path
	})
	for &entry in entries[:count] {
		if rule.fits(used, size, s.limit) {break}
		if entry.path == replacing || entry.path == keeping {continue}
		held, found := inspect_object(entry.path, allocator, fault)
		if found == .Failed {return .Io}
		if found == .Gone {used -= entry.size; continue}
		entry.lock = held.lock
		entry.removable = held.removable && !rule.spared(roomy, program_seconds(time.now()), program_seconds(held.at))
		if entry.removable {
			used -= entry.size
		} else {
			file_unlock(&entry.lock)
		}
	}
	if !roomy && !rule.fits(used, size, s.limit) {return .Full}
	for entry in entries[:count] {
		if entry.removable && retire_object(s, entry.path, allocator, fault) == .Failed {return .Io}
	}
	return .None
}

// lifetime: the caller owns w and optional usage and fault. Publication consumes w.
program_publish :: proc(s: Program_Store, w: ^Work, record: rule.Record, name, label: string, allocator: mem.Allocator, usage: ^u64 = nil, prune_records := true, unshared := false, fault: ^Program_Fault = nil) -> (Program, Program_Error) {
	if fault != nil {fault^ = {}}
	defer work_discard(w)
	own_lock, own_status := program_lock(w.program, true, false, false, allocator, fault)
	if own_status != .Locked {return {}, .Io}
	defer file_unlock(&own_lock)
	product := program_product(own_lock, name, fault, w.program)
	if product.size == 0 {return {}, .Io}
	errno: i32
	if !program_mode(own_lock, &errno) {
		set_program_fault(fault, "chmod", w.program, errno)
		return {}, .Io
	}
	program, err := share_program(s, w, &own_lock, product, record, name, label, allocator, usage, prune_records, fault)
	if err == .None {return program, .None}
	if err == .Full {set_program_fault(fault, "make room", s.dir, 0)}
	if !unshared {
		program_close(&program)
		return {}, err
	}
	if program.lock != 0 {return program, .None}
	program = {path = w.program, product = product, lock = own_lock, allocator = w.allocator, private = w^}
	program.private.program = ""
	w^ = {}
	own_lock = 0
	return program, .None
}

// lifetime: work and own_lock belong to program_publish. A shared result owns its path and lock.
@(private)
share_program :: proc(s: Program_Store, w: ^Work, own_lock: ^File_Lock, product: rule.Product, record: rule.Record, name, label: string, allocator: mem.Allocator, usage: ^u64, prune_records: bool, fault: ^Program_Fault) -> (Program, Program_Error) {
	out, _ := os.split_path(w.program)
	size, _, sized := program_tree_size(out, allocator, fault)
	if sized != .Found {
		if sized == .Gone {set_program_fault(fault, "list", out, STORE_NOENT)}
		return {}, .Io
	}
	guard, result := store_lock(s, allocator, fault)
	if result != .Locked {return {}, .Io}
	defer file_unlock(&guard)
	objects, objects_err := strings.concatenate({s.dir, "/objects"}, allocator)
	if objects_err != nil {
		set_program_fault(fault, "allocate objects path in", s.dir, STORE_NOMEM)
		return {}, .Out_Of_Memory
	}
	defer delete(objects, allocator)
	if !program_directory(objects, fault) {return {}, .Io}
	dir, dir_err := object_path(s, product.digest, "", allocator)
	if dir_err != nil {
		set_program_fault(fault, "allocate object path in", objects, STORE_NOMEM)
		return {}, .Out_Of_Memory
	}
	defer delete(dir, allocator)
	path, path_err := strings.concatenate({dir, "/", name}, allocator)
	if path_err != nil {
		set_program_fault(fault, "allocate program path in", dir, STORE_NOMEM)
		return {}, .Out_Of_Memory
	}
	p := Program{path = path, product = product, allocator = allocator}
	published := false
	defer if !published {program_close(&p)}
	info, stat_errno := store_stat(dir, allocator)
	if stat_errno != 0 && stat_errno != STORE_NOENT {
		set_program_fault(fault, "stat", dir, stat_errno)
		return {}, .Io
	}
	if stat_errno == 0 && info.type == .Directory {
		lock, status := lock_fd(path, true, false, false, false, allocator)
		if status == .Locked {
			found := program_product(lock, name) if program_executable(lock) else rule.Product{}
			if product.size == found.size && rule.same_digest(product.digest, found.digest) {
				p.lock = lock
			} else {
				file_unlock(&lock)
			}
		}
	}
	store := Store{dir = s.dir, origin = s.origin}
	pending: Pending
	defer store_discard(&pending)
	if record.intact {
		piece, err := store_begin(store, record, label, allocator, product, fault)
		if err != .None {return {}, .Out_Of_Memory if err == .Out_Of_Memory else .Io}
		pending = piece
	}
	free: u64
	known: bool
	if s.soft {free, known = store_free(objects, allocator)}
	if room := make_room(s, objects, dir if p.lock == 0 else "", dir if p.lock != 0 else "",
	                     size if p.lock == 0 else 0, allocator, usage, rule.roomy(s.soft, known, free), fault); room != .None {return {}, room}
	if p.lock == 0 {
		if errno := store_rename(out, dir, allocator); errno != 0 {
			set_program_fault(fault, "rename", dir, errno)
			return {}, .Io
		}
		p.lock = own_lock^
		own_lock^ = 0
	}
	published = true
	errno: i32
	if !program_touch(p.lock, &errno) {
		set_program_fault(fault, "touch", path, errno)
		return p, .Io
	}
	if store_publish(&pending, fault) != .None {return p, .Io}
	if prune_records && record.intact {
		prune_records_locked(store, {record.key}, STORE_LIMIT, allocator, fault)
	}
	return p, .None
}

// The caller holds the key lock. Another compiler may have published before it was acquired.
program_after_key :: proc(s: Program_Store, fresh: bool, now: rule.Inputs, name: string, allocator: mem.Allocator) -> (Program, bool) {
	return program_open(s, fresh, now, name, allocator)
}
