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
}
Program :: struct {
	path: string, // lifetime: Program owns the path and lock.
	product: rule.Product,
	lock: File_Lock,
	allocator: mem.Allocator,
}
Work :: struct {
	dir, program: string, // lifetime: Work owns the paths, directory and lock.
	lock: File_Lock,
	allocator: mem.Allocator,
}

@(private)
store_lock :: proc(s: Program_Store, allocator: mem.Allocator) -> (File_Lock, Lock_Result) {
	return program_named_lock(s, "store", true, allocator)
}

@(private)
program_named_lock :: proc(s: Program_Store, name: string, wait: bool, allocator: mem.Allocator) -> (File_Lock, Lock_Result) {
	dir, err := strings.concatenate({s.dir, "/locks"}, allocator)
	if err != nil {return 0, .Failed}
	defer delete(dir, allocator)
	if !program_directory(dir) {return 0, .Failed}
	path, path_err := strings.concatenate({dir, "/", name}, allocator)
	if path_err != nil {return 0, .Failed}
	defer delete(path, allocator)
	return file_lock(path, false, wait, false, allocator)
}

@(private)
program_directory :: proc(path: string) -> bool {
	if os.make_directory_all(path) != nil && !os.is_directory(path) {return false}
	return program_is_directory(path, context.temp_allocator)
}

@(private)
program_is_directory :: proc(path: string, allocator: mem.Allocator) -> bool {
	info, err := os.lstat(path, allocator)
	if err != nil {return false}
	defer os.file_info_delete(info, allocator)
	return info.type == .Directory
}

key_lock :: proc(s: Program_Store, key: rule.Digest, wait: bool, allocator: mem.Allocator) -> (File_Lock, Lock_Result) {
	if !program_directory(s.dir) {return 0, .Failed}
	wire := hex_digest(key)
	return program_named_lock(s, string(wire[:3]), wait, allocator)
}

program_inherit :: proc(p: Program) -> bool {return lock_inherit(p.lock)}

program_close :: proc(p: ^Program) {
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
	p := Program{path, named, lock, allocator}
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

program_printed :: proc(p: Program) -> Program_Error {
	dir, _ := os.split_path(p.path)
	path, err := strings.concatenate({dir, "/printed"}, p.allocator)
	if err != nil {return .Out_Of_Memory}
	defer delete(path, p.allocator)
	mark, status := file_lock(path, false, true, false, p.allocator)
	if status != .Locked {return .Io}
	ok := program_touch(mark)
	file_unlock(&mark)
	return .None if ok else .Io
}

@(private)
clear_abandoned :: proc(root: string, allocator: mem.Allocator) -> bool {
	entries, err := os.read_directory_by_path(root, -1, allocator)
	if err != nil {return false}
	defer os.file_info_slice_delete(entries, allocator)
	for entry in entries {
		if entry.type != .Directory {continue}
		dir, dir_err := strings.concatenate({root, "/", entry.name}, allocator)
		if dir_err != nil {return false}
		defer delete(dir, allocator)
		path, path_err := strings.concatenate({dir, "/lock"}, allocator)
		if path_err != nil {return false}
		defer delete(path, allocator)
		lock, status := lock_fd(path, false, false, false, false, allocator)
		if status == .Busy {continue}
		defer file_unlock(&lock)
		if status != .Locked {
			info, stat_err := os.lstat(path, allocator)
			if stat_err == nil {os.file_info_delete(info, allocator); return false}
			if stat_err != .Not_Exist {return false}
		}
		// An abandoned compiler can still be writing here. Cleanup is best effort.
		os.remove_all(dir)
	}
	return true
}

work_begin :: proc(s: Program_Store, name: string, allocator: mem.Allocator) -> (Work, Program_Error) {
	if !program_directory(s.dir) {return {}, .Io}
	guard, status := store_lock(s, allocator)
	if status != .Locked {return {}, .Io}
	defer file_unlock(&guard)
	root, err := strings.concatenate({s.dir, "/work"}, allocator)
	if err != nil {return {}, .Out_Of_Memory}
	defer delete(root, allocator)
	if !program_directory(root) || !clear_abandoned(root, allocator) {return {}, .Io}
	dir, dir_err := os.make_directory_temp(root, fmt.tprintf("%d.", os.get_pid()), allocator)
	if dir_err != nil {return {}, .Io}
	work := Work{dir = dir, allocator = allocator}
	ok := false
	defer if !ok {work_discard(&work)}
	lock_path, path_err := strings.concatenate({dir, "/lock"}, allocator)
	if path_err != nil {return {}, .Out_Of_Memory}
	defer delete(lock_path, allocator)
	work.lock, status = file_lock(lock_path, false, false, false, allocator)
	if status != .Locked {return {}, .Io}
	out, out_err := strings.concatenate({dir, "/out"}, allocator)
	if out_err != nil {return {}, .Out_Of_Memory}
	defer delete(out, allocator)
	if !program_directory(out) {return {}, .Io}
	program, program_err := strings.concatenate({out, "/", name}, allocator)
	if program_err != nil {return {}, .Out_Of_Memory}
	work.program = program
	ok = true
	return work, .None
}

work_discard :: proc(w: ^Work) {
	if w.dir == "" {return}
	os.remove_all(w.dir)
	file_unlock(&w.lock)
	delete(w.program, w.allocator)
	delete(w.dir, w.allocator)
	w^ = {}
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
program_tree_size :: proc(path: string, allocator: mem.Allocator, depth := 0) -> (u64, time.Time, bool) {
	if depth > 128 {return 0, {}, false}
	entries, err := os.read_directory_by_path(path, -1, allocator)
	if err != nil {return 0, {}, false}
	defer os.file_info_slice_delete(entries, allocator)
	total: u64
	last_use: time.Time
	for entry in entries {
		size: u64
		if entry.type == .Directory {
			child, child_err := strings.concatenate({path, "/", entry.name}, allocator)
			if child_err != nil {return 0, {}, false}
			defer delete(child, allocator)
			ok: bool
			size, _, ok = program_tree_size(child, allocator, depth+1)
			if !ok {return 0, {}, false}
		} else if entry.type == .Regular {
			if entry.size < 0 {return 0, {}, false}
			size = u64(entry.size)
			if entry.name != "printed" && time.diff(last_use, entry.modification_time) > 0 {
				last_use = entry.modification_time
			}
		}
		if size > max(u64)-total {return 0, {}, false}
		total += size
	}
	return total, last_use, true
}

@(private)
program_seconds :: proc(at: time.Time) -> u64 {
	return u64(max(i64(0), time.to_unix_seconds(at)))
}

@(private)
inspect_object :: proc(path: string, allocator: mem.Allocator) -> (Object_Entry, bool) {
	if !program_is_directory(path, allocator) {return {}, false}
	entries, err := os.read_directory_by_path(path, -1, allocator)
	if err != nil {return {}, false}
	defer os.file_info_slice_delete(entries, allocator)
	candidate := Object_Entry{path = path}
	printed := false
	printed_at: u64
	held := false
	for entry in entries {
		if entry.name == "printed" || entry.type != .Regular {continue}
		if candidate.lock != 0 {held = true; break}
		file, path_err := strings.concatenate({path, "/", entry.name}, allocator)
		if path_err != nil {return {}, false}
		defer delete(file, allocator)
		status: Lock_Result
		candidate.lock, status = lock_fd(file, false, false, false, false, allocator)
		held = status != .Locked
		if held {break}
	}
	mark, alloc_err := strings.concatenate({path, "/printed"}, allocator)
	if alloc_err != nil {file_unlock(&candidate.lock); return {}, false}
	defer delete(mark, allocator)
	info, stat_err := os.lstat(mark, allocator)
	if stat_err == nil {
		defer os.file_info_delete(info, allocator)
		printed = info.type == .Regular
		printed_at = program_seconds(info.modification_time)
	} else if stat_err != .Not_Exist {
		file_unlock(&candidate.lock)
		return {}, false
	}
	candidate.removable = rule.may_remove(held, printed, program_seconds(time.now()), printed_at)
	return candidate, true
}

@(private)
retire_object :: proc(s: Program_Store, path: string, allocator: mem.Allocator) -> bool {
	grave, err := strings.concatenate({s.dir, "/work/old.", fmt.tprintf("%016x", rand.uint64())}, allocator)
	if err != nil {return false}
	defer delete(grave, allocator)
	return os.rename(path, grave) == nil && os.remove_all(grave) == nil
}

program_remove :: proc(s: Program_Store, digest: rule.Digest, allocator: mem.Allocator) -> Removal {
	guard, status := store_lock(s, allocator)
	if status != .Locked {return .Failed}
	defer file_unlock(&guard)
	path, err := object_path(s, digest, "", allocator)
	if err != nil {return .Failed}
	defer delete(path, allocator)
	if !os.exists(path) {return .Missing}
	entry, ok := inspect_object(path, allocator)
	if !ok {return .Failed}
	defer file_unlock(&entry.lock)
	if !entry.removable {return .In_Use}
	return .Removed if retire_object(s, path, allocator) else .Failed
}

@(private)
// lifetime: usage, if supplied, belongs to the caller and receives the pre-eviction byte count.
make_room :: proc(s: Program_Store, objects, replacing, keeping: string, size: u64, allocator: mem.Allocator, usage: ^u64) -> Program_Error {
	infos, err := os.read_directory_by_path(objects, -1, allocator)
	if err != nil {return .Io}
	defer os.file_info_slice_delete(infos, allocator)
	entries, alloc_err := make([]Object_Entry, len(infos), allocator)
	if alloc_err != nil {return .Out_Of_Memory}
	defer delete(entries, allocator)
	count := 0
	defer for &entry in entries[:count] {
		file_unlock(&entry.lock)
		delete(entry.path, allocator)
	}
	used: u64
	replacement := -1
	for info in infos {
		if info.type != .Directory {continue}
		path, path_err := strings.concatenate({objects, "/", info.name}, allocator)
		if path_err != nil {return .Out_Of_Memory}
		bytes, at, ok := program_tree_size(path, allocator)
		if !ok || bytes > max(u64)-used {delete(path, allocator); return .Io}
		used += bytes
		if path == replacing {replacement = count}
		entries[count] = {path = path, size = bytes, at = at}
		count += 1
	}
	if usage != nil {usage^ = used}
	if replacement >= 0 {
		entry := &entries[replacement] // lifetime: entries is a fixed slice owned by this scan.
		held, ok := inspect_object(entry.path, allocator)
		if !ok {return .Io}
		entry.lock, entry.removable = held.lock, held.removable
		if !entry.removable {return .Full}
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
		held, ok := inspect_object(entry.path, allocator)
		if !ok {return .Io}
		entry.lock, entry.removable = held.lock, held.removable
		if entry.removable {
			used -= entry.size
		} else {
			file_unlock(&entry.lock)
		}
	}
	if !rule.fits(used, size, s.limit) {return .Full}
	for entry in entries[:count] {
		if entry.removable && !retire_object(s, entry.path, allocator) {return .Io}
	}
	return .None
}

// lifetime: the caller owns w and optional usage through this call. Publication consumes w.
program_publish :: proc(s: Program_Store, w: ^Work, record: rule.Record, name, label: string, allocator: mem.Allocator, usage: ^u64 = nil, prune_records := true) -> (Program, Program_Error) {
	defer work_discard(w)
	own_lock, own_status := lock_fd(w.program, true, false, false, false, allocator)
	if own_status != .Locked {return {}, .Io}
	defer file_unlock(&own_lock)
	product := program_product(own_lock, name)
	if product.size == 0 || !program_mode(own_lock) {return {}, .Io}
	out, _ := os.split_path(w.program)
	size, _, ok := program_tree_size(out, allocator)
	if !ok {return {}, .Io}
	guard, result := store_lock(s, allocator)
	if result != .Locked {return {}, .Io}
	defer file_unlock(&guard)
	objects, objects_err := strings.concatenate({s.dir, "/objects"}, allocator)
	if objects_err != nil {return {}, .Out_Of_Memory}
	defer delete(objects, allocator)
	if !program_directory(objects) {return {}, .Io}
	dir, dir_err := object_path(s, product.digest, "", allocator)
	if dir_err != nil {return {}, .Out_Of_Memory}
	defer delete(dir, allocator)
	path, path_err := strings.concatenate({dir, "/", name}, allocator)
	if path_err != nil {return {}, .Out_Of_Memory}
	p := Program{path, product, 0, allocator}
	published := false
	defer if !published {program_close(&p)}
	if program_is_directory(dir, allocator) {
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
	pending: Pending
	defer store_discard(&pending)
	if record.intact {
		piece, err := store_begin(Store{dir = s.dir, origin = s.origin}, record, label, allocator, product)
		if err != .None {return {}, .Out_Of_Memory if err == .Out_Of_Memory else .Io}
		pending = piece
	}
	if room := make_room(s, objects, dir if p.lock == 0 else "", dir if p.lock != 0 else "",
	                     size if p.lock == 0 else 0, allocator, usage); room != .None {return {}, room}
	if p.lock == 0 {
		if os.rename(out, dir) != nil {return {}, .Io}
		p.lock = own_lock
		own_lock = 0
	}
	if !program_touch(p.lock) || store_publish(&pending) != .None {return {}, .Io}
	if prune_records && record.intact && prune_records_locked(Store{dir = s.dir, origin = s.origin}, {record.key}, STORE_LIMIT, allocator) != .None {return {}, .Io}
	published = true
	return p, .None
}

// The caller holds the key lock. Another compiler may have published before it was acquired.
program_after_key :: proc(s: Program_Store, fresh: bool, now: rule.Inputs, name: string, allocator: mem.Allocator) -> (Program, bool) {
	return program_open(s, fresh, now, name, allocator)
}
