#+build !windows
package reuse

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import rule "rule"

@(test)
program_work_ignores_failed_abandoned_removal :: proc(t: ^testing.T) {
	if posix.geteuid() == 0 {return} // Root can remove files from a read-only directory.
	a := context.allocator
	dir, dir_err := os.make_directory_temp(".raven", "program-abandoned.", a)
	if !testing.expect(t, dir_err == nil) {return}
	defer delete(dir, a)
	defer testing.expect(t, os.remove_all(dir) == nil)
	out := fmt.tprintf("%s/work/x/out", dir)
	if !testing.expect(t, os.make_directory_all(out) == nil) {return}
	file := fmt.tprintf("%s/app", out)
	if !testing.expect(t, os.write_entire_file(file, "fixture") == nil) {return}
	if !testing.expect(t, os.chmod(out, {.Read_User, .Execute_User}) == nil) {return}
	defer testing.expect(t, os.chmod(out, {.Read_User, .Write_User, .Execute_User}) == nil)
	work, err := work_begin(Program_Store{dir = dir, limit = 4096}, "app", a)
	defer work_discard(&work)
	testing.expect_value(t, err, Program_Error.None)
	testing.expect(t, os.exists(file))
}

@(test)
program_record_format :: proc(t: ^testing.T) {
	digest := hex_digest(content_digest("program"))
	wire := string(digest[:])
	header := fmt.tprintf("raven-verify-record 1\nresult passed\nkey %s\npart test\nat 99\n", wire)
	for sample in ([]struct {line: string, valid: bool, size: u64}{
		{"", true, 0},
		{fmt.tprintf("program %s 1\n", wire), true, 1},
		{fmt.tprintf("program %s 18446744073709551615\n", wire), true, max(u64)},
		{fmt.tprintf("program %s 18446744073709551616\n", wire), false, 0},
		{fmt.tprintf("program %s 0\n", wire), false, 0},
		{fmt.tprintf("program %s 01\n", wire), false, 0},
		{fmt.tprintf("program %s +1\n", wire), false, 0},
		{fmt.tprintf("program %s -1\n", wire), false, 0},
		{fmt.tprintf("program %s 1 \n", wire), false, 0},
		{fmt.tprintf("program %s  1\n", wire), false, 0},
		{"program bad 1\n", false, 0},
		{fmt.tprintf("program %s 1\nprogram %s 1\n", wire, wire), false, 0},
	}) {
		body := fmt.tprintf("%s%s", header, sample.line)
		sum := hex_digest(content_digest(body))
		record, at, product := parse_record(fmt.tprintf("%ssum %s\n", body, string(sum[:])))
		testing.expect_value(t, record.intact, sample.valid)
		testing.expect_value(t, product.size, sample.size)
		if sample.valid {testing.expect_value(t, at, i64(99))}
	}
}

@(test)
program_locks_and_allocations :: proc(t: ^testing.T) {
	a := context.allocator
	dir, dir_err := os.make_directory_temp(".raven", "program-unit.", a)
	if !testing.expect(t, dir_err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	store := Program_Store{dir = dir, limit = 4096}
	now := rule.Inputs{known = true, key = content_digest("test")}
	guard, acquired := key_lock(store, now.key, false, a)
	if !testing.expect_value(t, acquired, Lock_Result.Locked) {return}
	defer file_unlock(&guard)
	other, blocked := key_lock(store, now.key, false, a)
	defer file_unlock(&other)
	testing.expect_value(t, blocked, Lock_Result.Busy)
	file_unlock(&guard)
	record := rule.record_of(.Passed, now)
	for unshared in ([2]bool{false, true}) {
		for at in 1..=150 {
			work, err := work_begin(store, "app", a)
			if !testing.expect_value(t, err, Program_Error.None) {return}
			defer work_discard(&work)
			if !testing.expect(t, os.write_entire_file(work.program, "fixture") == nil) {return}
			fault := Fault{allocator = a, at = at}
			// lifetime: fault lives through publish and the release of any returned program.
			failing := mem.Allocator{fail_alloc, &fault}
			program, result := program_publish(store, &work, record, "app", "fixture", failing, unshared = unshared)
			if result != .None {
				testing.expect_value(t, program.lock, File_Lock(0))
				testing.expect(t, work.dir == "")
			}
			if unshared && result == .None {
				data, read_err := os.read_entire_file(program.path, a)
				if testing.expect(t, read_err == nil) {
					testing.expect_value(t, string(data), "fixture")
					delete(data, a)
				}
			}
			program_close(&program)
			lock, status := store_lock(store, a)
			testing.expect_value(t, status, Lock_Result.Locked)
			file_unlock(&lock)
			if result == .None && fault.calls < at {break}
		}
	}
	valid, opened := program_open(store, false, now, "app", a)
	if !testing.expect(t, opened) {return}
	defer program_close(&valid)
	testing.expect_value(t, program_remove(store, valid.product.digest, a), Removal.In_Use)
	for at in 1..=32 {
		fault := Fault{allocator = a, at = at}
		// lifetime: fault lives through open and the release of any returned program.
		failing := mem.Allocator{fail_alloc, &fault}
		program, hit := program_open(store, false, now, "app", failing)
		testing.expect_value(t, hit, fault.calls < at)
		program_close(&program)
		if hit {break}
	}
	digest := valid.product.digest
	program_close(&valid)
	testing.expect_value(t, program_remove(store, digest, a), Removal.Removed)
}

@(test)
program_record_pass_bytes :: proc(t: ^testing.T) {
	a := context.allocator
	dir, dir_err := os.make_directory_temp(".raven", "program-record.", a)
	if !testing.expect(t, dir_err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	now := rule.Inputs{known = true, key = content_digest("test")}
	item, err := store_begin(Store{dir = dir}, rule.record_of(.Passed, now), "fixture", a)
	if !testing.expect_value(t, err, Store_Error.None) {return}
	defer store_discard(&item)
	data, read_err := os.read_entire_file(item.temp, a)
	if !testing.expect(t, read_err == nil) {return}
	defer delete(data, a)
	key := hex_digest(now.key)
	_, at, _ := parse_record(string(data))
	body := fmt.tprintf("raven-verify-record 1\nresult passed\nkey %s\npart fixture\nat %d\n", string(key[:]), at)
	sum := hex_digest(content_digest(body))
	testing.expect(t, strings.compare(string(data), fmt.tprintf("%ssum %s\n", body, string(sum[:]))) == 0)
}

@(test)
program_read_checks_stored_bytes :: proc(t: ^testing.T) {
	a := context.allocator
	dir, dir_err := os.make_directory_temp(".raven", "program-read.", a)
	if !testing.expect(t, dir_err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	store := Program_Store{dir = dir, limit = 4096}
	now := rule.Inputs{known = true, key = content_digest("read")}
	record := rule.record_of(.Passed, now)
	work, work_err := work_begin(store, "app", a)
	if !testing.expect(t, work_err == .None) {return}
	defer work_discard(&work)
	if !testing.expect(t, os.write_entire_file(work.program, "fixture") == nil) {return}
	program, publish_err := program_publish(store, &work, record, "app", "fixture", a)
	if !testing.expect(t, publish_err == .None) {return}
	defer program_close(&program)
	for at in 1..=32 {
		fault := Fault{allocator = a, at = at}
		// lifetime: fault lives through program_read and deletion of its result.
		failing := mem.Allocator{fail_alloc, &fault}
		bytes, ok := program_read(store, false, now, "app", failing)
		testing.expect_value(t, ok, fault.calls < at)
		if ok {testing.expect_value(t, string(bytes), "fixture")}
		delete(bytes, failing)
		if ok {break}
	}

	other := rule.Inputs{known = true, key = content_digest("other")}
	s := Store{dir = dir}
	path, path_err := record_path(s, now.key, a)
	if !testing.expect(t, path_err == nil) {return}
	defer delete(path, a)
	other_path, other_err := record_path(s, other.key, a)
	if !testing.expect(t, other_err == nil) {return}
	defer delete(other_path, a)
	if !testing.expect(t, os.copy_file(other_path, path) == nil) {return}
	testing.expect(t, !program_present(store, false, other, "app", a))
	wrong_key, wrong_key_ok := program_read(store, false, other, "app", a)
	defer delete(wrong_key, a)
	testing.expect(t, wrong_key == nil && !wrong_key_ok)

	huge := rule.Product{program.product.digest, max(u64)}
	pending, pending_err := store_begin(s, rule.record_of(.Passed, other), "huge", a, huge)
	if !testing.expect(t, pending_err == .None) {return}
	defer store_discard(&pending)
	if !testing.expect(t, store_publish(&pending) == .None) {return}
	testing.expect(t, !program_present(store, false, other, "app", a))
	oversize, oversize_ok := program_read(store, false, other, "app", a)
	defer delete(oversize, a)
	testing.expect(t, oversize == nil && !oversize_ok)

	if !testing.expect(t, os.chmod(program.path, {.Read_User, .Write_User, .Execute_User}) == nil) {return}
	for text in ([?]string{"changed", "short"}) {
		if !testing.expect(t, os.write_entire_file(program.path, text) == nil) {return}
		testing.expect_value(t, program_present(store, false, now, "app", a), text == "changed")
		bytes, ok := program_read(store, false, now, "app", a)
		defer delete(bytes, a)
		testing.expect(t, bytes == nil && !ok)
	}
}

@(test)
shared_record_and_allocation_failure :: proc(t: ^testing.T) {
	a := context.allocator
	dir, dir_err := os.make_directory_temp(".raven", "shared-record.", a)
	if !testing.expect(t, dir_err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	s := Store{dir = dir, origin = "/checkout with space\n"}
	first := content_digest("first")
	second := content_digest("second")
	for key in ([2]rule.Digest{first, second}) {
		record := rule.record_of(.Passed, {known = true, key = key})
		if !testing.expect_value(t, store_put(s, record, "fixture", a), Store_Error.None) {return}
		parsed, from := store_lookup_from(s, key, a)
		testing.expect(t, parsed.intact)
		testing.expect_value(t, from, "/checkout with space?")
		delete(from, a)
	}
	for at in 1..=64 {
		fault := Fault{allocator = a, at = at}
		// lifetime: the failing allocator borrows fault for this store call.
		failing := mem.Allocator{fail_alloc, &fault}
		hits: [2]bool
		err := store_use(s, {first, second}, hits[:], failing)
		if err != .None {testing.expect(t, !hits[0] && !hits[1])}
		if fault.calls < at {
			testing.expect(t, err == .None && hits[0] && hits[1])
			break
		}
	}
	fault := Fault{allocator = a, at = 1}
	// lifetime: the capture borrows fault for the attempted reason allocation.
	failing := mem.Allocator{fail_alloc, &fault}
	capture := Capture{allocator = failing}
	stay_local(&capture, "source", " is behind a symbolic link")
	testing.expect(t, !capture_end(&capture).known)
}

@(test)
shared_private_directory :: proc(t: ^testing.T) {
	a := context.allocator
	root, err := os.make_directory_temp(".raven", "shared-private.", a)
	if !testing.expect(t, err == nil) {return}
	defer delete(root, a)
	defer os.remove_all(root)
	dir := fmt.tprintf("%s/store", root)
	testing.expect(t, private_directory(dir, false, a) && !os.exists(dir))
	if !testing.expect(t, private_directory(dir, true, a)) {return}
	testing.expect(t, private_directory(dir, false, a))
	alias := fmt.tprintf("%s/alias", root)
	if !testing.expect(t, os.symlink(dir, alias) == nil) {return}
	testing.expect(t, !private_directory(alias, false, a))
	if !testing.expect(t, os.chmod(dir, {.Read_User, .Write_User, .Execute_User, .Write_Group}) == nil) {return}
	testing.expect(t, !private_directory(dir, false, a))
}

@(test)
program_scan_vanished :: proc(t: ^testing.T) {
	a := context.allocator
	dir, err := os.make_directory_temp(".raven", "program-vanish.", a)
	if !testing.expect(t, err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	s := Program_Store{dir = dir, limit = 4096}
	other, begun := work_begin(s, "app", a)
	if !testing.expect_value(t, begun, Program_Error.None) {return}
	defer work_discard(&other)
	grave := fmt.tprintf("%s/work/old.interrupted", dir)
	if !testing.expect(t, os.make_directory(grave) == nil) {return}
	if !testing.expect(t, os.write_entire_file(fmt.tprintf("%s/out", grave), "retired program") == nil) {return}
	scan, listed := work_scan(s, a)
	if !testing.expect_value(t, listed, Program_Error.None) {return}
	defer work_scan_close(&scan)
	testing.expect_value(t, len(scan.names), 2)
	work_discard(&other)
	work, opened := work_open(s, &scan, "app", a)
	defer work_discard(&work)
	if !testing.expect_value(t, opened, Program_Error.None) {return}
	testing.expect(t, !os.exists(grave))

	objects := fmt.tprintf("%s/objects", dir)
	for name in ([2]string{"gone", "kept"}) {
		path := fmt.tprintf("%s/%s", objects, name)
		if !testing.expect(t, os.make_directory_all(path) == nil) {return}
		if !testing.expect(t, os.write_entire_file(fmt.tprintf("%s/app", path), name) == nil) {return}
	}
	names, errno := store_names(objects, a)
	if !testing.expect_value(t, errno, i32(0)) {return}
	defer store_names_delete(names, a)
	testing.expect_value(t, len(names), 2)
	if !testing.expect(t, os.remove_all(fmt.tprintf("%s/gone", objects)) == nil) {return}
	for name in names {
		path := fmt.tprintf("%s/%s", objects, name)
		_, present := store_entry(path, a)
		size, _, sized := program_tree_size(path, a)
		want := Entry_Result.Gone if name == "gone" else .Found
		testing.expect_value(t, present, want)
		testing.expect_value(t, sized, want)
		testing.expect_value(t, size, u64(0) if name == "gone" else u64(len(name)))
	}
}

@(test)
program_fault_named :: proc(t: ^testing.T) {
	if posix.geteuid() == 0 {return}
	a := context.allocator
	dir, err := os.make_directory_temp(".raven", "program-fault.", a)
	if !testing.expect(t, err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/work", dir)
	if !testing.expect(t, os.make_directory(path) == nil) {return}
	if !testing.expect(t, os.chmod(path, {}) == nil) {return}
	defer testing.expect(t, os.chmod(path, {.Read_User, .Write_User, .Execute_User}) == nil)
	fault: Program_Fault
	work, result := work_begin({dir = dir}, "app", a, &fault)
	defer work_discard(&work)
	testing.expect_value(t, result, Program_Error.Io)
	testing.expect_value(t, fault.operation, "list")
	testing.expect_value(t, fault_path(&fault), path)
	testing.expect_value(t, fault.errno, i32(posix.Errno.EACCES))
}

@(test)
program_unshared :: proc(t: ^testing.T) {
	if posix.geteuid() == 0 {return}
	a := context.allocator
	dir, err := os.make_directory_temp(".raven", "program-unshared.", a)
	if !testing.expect(t, err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	s := Program_Store{dir = dir, limit = 4096}
	objects := fmt.tprintf("%s/objects", dir)
	if !testing.expect(t, os.make_directory(objects) == nil) {return}
	if !testing.expect(t, os.chmod(objects, {.Read_User, .Execute_User}) == nil) {return}
	defer testing.expect(t, os.chmod(objects, {.Read_User, .Write_User, .Execute_User}) == nil)
	for unshared in ([2]bool{false, true}) {
		work, begun := work_begin(s, "app", a)
		if !testing.expect_value(t, begun, Program_Error.None) {return}
		defer work_discard(&work)
		if !testing.expect(t, os.write_entire_file(work.program, "own bytes") == nil) {return}
		fault: Program_Fault
		p, result := program_publish(s, &work, {}, "app", "fixture", a, unshared = unshared, fault = &fault)
		defer program_close(&p)
		testing.expect_value(t, fault.operation, "rename")
		testing.expect_value(t, fault.errno, i32(posix.Errno.EACCES))
		testing.expect(t, work.dir == "")
		if !unshared {
			testing.expect_value(t, result, Program_Error.Io)
			continue
		}
		if !testing.expect(t, result == .None && p.private.dir != "") {return}
		data, read_err := os.read_entire_file(p.path, a)
		if !testing.expect(t, read_err == nil) {return}
		defer delete(data, a)
		testing.expect_value(t, string(data), "own bytes")
		active, scanned := work_begin(s, "app", a)
		work_discard(&active)
		testing.expect_value(t, scanned, Program_Error.None)
		testing.expect(t, os.is_file(p.path))
		path, clone_err := strings.clone(p.path, a)
		if !testing.expect(t, clone_err == nil) {return}
		defer delete(path, a)
		if !testing.expect_value(t, program_printed(&p), Program_Error.None) {return}
		program_close(&p)
		next, cleaned := work_begin(s, "app", a)
		work_discard(&next)
		testing.expect_value(t, cleaned, Program_Error.None)
		testing.expect(t, os.is_file(path))
		out, _ := os.split_path(path)
		mark := fmt.tprintf("%s/printed", out)
		if !testing.expect(t, set_program_age(mark, 2)) {return}
		next, cleaned = work_begin(s, "app", a)
		work_discard(&next)
		testing.expect_value(t, cleaned, Program_Error.None)
		testing.expect(t, !os.exists(path))
	}
}

set_program_age :: proc(path: string, hours: i64) -> bool {
	a := context.allocator
	cp, err := strings.clone_to_cstring(path, a)
	if err != nil {return false}
	defer delete(cp, a)
	secs := time.to_unix_seconds(time.now()) - hours*3600
	stamp := posix.timespec{tv_sec = posix.time_t(secs)}
	times := [2]posix.timespec{stamp, stamp}
	return posix.utimensat(posix.AT_FDCWD, cp, &times, {}) == .OK
}

@(test)
program_soft_limit :: proc(t: ^testing.T) {
	a := context.allocator
	dir, err := os.make_directory_temp(".raven", "program-retention.", a)
	if !testing.expect(t, err == nil) {return}
	defer delete(dir, a)
	defer os.remove_all(dir)
	objects := fmt.tprintf("%s/objects", dir)
	if !testing.expect(t, os.make_directory(fmt.tprintf("%s/work", dir)) == nil) {return}
	s := Program_Store{dir = dir, limit = 2, soft = true}
	for roomy in ([2]bool{true, false}) {
		for age in ([3]i64{5, 3, 1}) {
			path := fmt.tprintf("%s/%d", objects, age)
			if !testing.expect(t, program_directory(path)) {return}
			app := fmt.tprintf("%s/app", path)
			if !testing.expect(t, os.write_entire_file(app, "x") == nil && set_program_age(app, age)) {return}
		}
		added := u64(1) if roomy else 2
		fits := make_room(s, objects, "", "", added, a, nil, roomy)
		if !testing.expect_value(t, fits, Program_Error.None) {return}
		for age in ([3]i64{5, 3, 1}) {
			testing.expect_value(t, os.exists(fmt.tprintf("%s/%d", objects, age)), roomy && age != 5)
		}
	}
}
