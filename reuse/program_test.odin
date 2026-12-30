#+build !windows
package reuse

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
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
	work, err := work_begin(Program_Store{dir, 4096}, "app", a)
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
	store := Program_Store{dir, 4096}
	now := rule.Inputs{known = true, key = content_digest("test")}
	guard, acquired := key_lock(store, now.key, false, a)
	if !testing.expect_value(t, acquired, Lock_Result.Locked) {return}
	defer file_unlock(&guard)
	other, blocked := key_lock(store, now.key, false, a)
	defer file_unlock(&other)
	testing.expect_value(t, blocked, Lock_Result.Busy)
	file_unlock(&guard)
	record := rule.record_of(.Passed, now)
	for at in 1..=150 {
		work, err := work_begin(store, "app", a)
		if !testing.expect_value(t, err, Program_Error.None) {return}
		defer work_discard(&work)
		if !testing.expect(t, os.write_entire_file(work.program, "fixture") == nil) {return}
		fault := Fault{allocator = a, at = at}
		// lifetime: fault lives through publish and the release of any returned program.
		failing := mem.Allocator{fail_alloc, &fault}
		program, result := program_publish(store, &work, record, "app", "fixture", failing)
		if result != .None {
			testing.expect_value(t, program.lock, File_Lock(0))
			testing.expect(t, work.dir == "")
		}
		program_close(&program)
		lock, status := store_lock(store, a)
		testing.expect_value(t, status, Lock_Result.Locked)
		file_unlock(&lock)
		if result == .None && fault.calls < at {break}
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
	item, err := store_begin(Store{dir}, rule.record_of(.Passed, now), "fixture", a)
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
