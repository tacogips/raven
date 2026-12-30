#+build !windows
package reuse

import "core:c"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"

slot_try :: proc(p: ^Slot_Pool) -> (Slot, Slot_Result) {
	slot, status := slot_try_guarded(p)
	if status == .Failed {slot_leave(p)}
	return slot, status
}

@(private = "file")
slot_try_guarded :: proc(p: ^Slot_Pool) -> (Slot, Slot_Result) {
	if p.count < 1 || p.count > 1024 || !strings.has_prefix(p.dir, "/") || !program_directory(p.dir) {
		return {}, .Failed
	}
	guard_path, guard_err := strings.concatenate({p.dir, "/guard"}, p.allocator)
	if guard_err != nil {return {}, .Failed}
	defer delete(guard_path, p.allocator)
	guard, locked := file_lock(guard_path, false, false, false, p.allocator)
	if locked != .Locked {return {}, .Waiting if locked == .Busy else .Failed}
	defer file_unlock(&guard)

	numbers, read_ok := slot_tickets(p.dir, p.allocator)
	if !read_ok {return {}, .Failed}
	defer delete(numbers)
	if p.ticket == 0 {
		highest: u64
		for number in numbers {highest = max(highest, number)}
		if highest == max(u64) {return {}, .Failed}
		number := highest + 1
		path, path_err := ticket_path(p.dir, number, p.allocator)
		if path_err != nil {return {}, .Failed}
		defer delete(path, p.allocator)
		ticket, status := file_lock(path, false, false, false, p.allocator)
		if status != .Locked {return {}, .Failed}
		p.ticket, p.number = ticket, number
	}
	if !program_touch(p.ticket) {return {}, .Failed}

	now := time.now()
	for number in numbers {
		if number >= p.number {continue}
		path, path_err := ticket_path(p.dir, number, p.allocator)
		if path_err != nil {return {}, .Failed}
		status := slot_older_ticket(path, now, p.allocator)
		delete(path, p.allocator)
		if status != .Got {return {}, status}
	}
	for index in 0 ..< p.count {
		path, path_err := slot_path(p.dir, index, p.allocator)
		if path_err != nil {return {}, .Failed}
		lock, status := file_lock(path, false, false, false, p.allocator)
		delete(path, p.allocator)
		switch status {
		case .Failed: return {}, .Failed
		case .Busy: continue
		case .Locked:
			slot_leave(p)
			return {lock, index}, .Got
		}
	}
	return {}, .Waiting
}

// Reads names only. Concurrent slot_leave can remove an entry before it can be stat'ed.
@(private = "file")
slot_tickets :: proc(dir: string, allocator: mem.Allocator) -> ([dynamic]u64, bool) {
	path, path_err := strings.clone_to_cstring(dir, allocator)
	if path_err != nil {return nil, false}
	defer delete(path, allocator)
	handle := posix.opendir(path)
	if handle == nil {return nil, false}
	defer posix.closedir(handle)
	numbers, alloc_err := make([dynamic]u64, allocator)
	if alloc_err != nil {return nil, false}
	complete := false
	defer if !complete {delete(numbers)}
	for {
		posix.set_errno(.NONE)
		entry := posix.readdir(handle)
		if entry == nil {
			if posix.errno() != .NONE {return nil, false}
			break
		}
		name := string(cstring(&entry.d_name[0]))
		if len(name) != 23 || !strings.has_prefix(name, "ticket.") {continue}
		number, ok := strconv.parse_u64(name[7:], 16)
		if !ok {continue}
		if _, err := append(&numbers, number); err != nil {return nil, false}
	}
	complete = true
	return numbers, true
}

@(private)
slot_older_ticket :: proc(path: string, now: time.Time, allocator: mem.Allocator) -> Slot_Result {
	lock, status := lock_fd(path, false, false, false, false, allocator)
	if status == .Locked {
		err := os.remove(path)
		file_unlock(&lock)
		return .Got if err == nil || err == os.General_Error.Not_Exist else .Failed
	}
	info, err := os.lstat(path, allocator)
	if err == os.General_Error.Not_Exist {return .Got}
	if err != nil {return .Failed}
	defer os.file_info_delete(info, allocator)
	if status == .Failed || info.type != .Regular {return .Failed}
	return .Got if time.diff(info.modification_time, now) > 10*time.Second else .Waiting
}

@(private = "file")
ticket_path :: proc(dir: string, number: u64, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	buf: [23]byte
	return strings.concatenate({dir, "/", fmt.bprintf(buf[:], "ticket.%016x", number)}, allocator)
}

@(private = "file")
slot_path :: proc(dir: string, index: int, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	buf: [24]byte
	return strings.concatenate({dir, "/", fmt.bprintf(buf[:], "slot.%d", index)}, allocator)
}

slot_leave :: proc(p: ^Slot_Pool) {
	if p.ticket == 0 {return}
	// Unlink while still holding the ticket. The next caller may reuse its number.
	path, err := ticket_path(p.dir, p.number, p.allocator)
	if err == nil {
		os.remove(path)
		delete(path, p.allocator)
	}
	file_unlock(&p.ticket)
	p.number = 0
}

slot_release :: proc(s: ^Slot) {
	if s.lock == 0 {return}
	fd := posix.FD(i32(s.lock) - 1)
	for flock(fd, 8) != 0 && posix.errno() == .EINTR {}
	file_unlock(&s.lock)
	s.index = 0
}

slot_lend :: proc(s: Slot, on: bool) -> bool {
	if s.lock == 0 {return false}
	if on {return lock_inherit(s.lock)}
	fd := posix.FD(i32(s.lock) - 1)
	for {
		if posix.fcntl(fd, .SETFD, c.int(posix.FD_CLOEXEC)) == 0 {return true}
		if posix.errno() != .EINTR {return false}
	}
}

slot_taken :: proc(dir: string, index: int, allocator: mem.Allocator) -> bool {
	if index < 0 || index >= 1024 {return false}
	path, err := slot_path(dir, index, allocator)
	if err != nil {return false}
	defer delete(path, allocator)
	lock, status := lock_fd(path, false, false, false, false, allocator)
	file_unlock(&lock)
	return status == .Busy
}
