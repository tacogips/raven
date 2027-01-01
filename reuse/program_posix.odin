#+build !windows
package reuse

import "core:c"
import "core:crypto/sha2"
import "core:io"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import rule "rule"

foreign import libc "system:c"
@(private)
foreign libc {
	flock :: proc "c" (fd: posix.FD, operation: c.int) -> c.int ---
}

// lifetime: optional errno belongs to the caller and is written before closing a failed lock.
@(private)
lock_fd :: proc(path: string, shared, wait, create, inherit: bool, allocator: mem.Allocator, errno: ^i32 = nil) -> (File_Lock, Lock_Result) {
	cp, err := strings.clone_to_cstring(path, allocator)
	if err != nil {
		if errno != nil {errno^ = STORE_NOMEM}
		return 0, .Failed
	}
	defer delete(cp, allocator)
	flags := posix.O_Flags{.NOFOLLOW, .NONBLOCK, .CLOEXEC}
	if create {flags += {.CREAT, .RDWR}}
	fd := posix.open(cp, flags, posix.mode_t{.IRUSR, .IWUSR})
	for fd < 0 && posix.errno() == .EINTR {
		fd = posix.open(cp, flags, posix.mode_t{.IRUSR, .IWUSR})
	}
	if fd < 0 {
		if errno != nil {errno^ = i32(posix.errno())}
		return 0, .Failed
	}
	locked := false
	defer if !locked {posix.close(fd)}
	if fd >= posix.FD(max(i32)) {
		if errno != nil {errno^ = i32(posix.Errno.EMFILE)}
		return 0, .Failed
	}
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK {
		if errno != nil {errno^ = i32(posix.errno())}
		return 0, .Failed
	}
	if !posix.S_ISREG(st.st_mode) {
		if errno != nil {errno^ = i32(posix.Errno.EINVAL)}
		return 0, .Failed
	}
	op := c.int(1 if shared else 2)
	if !wait {op |= 4}
	for flock(fd, op) != 0 {
		code := posix.errno()
		if code == .EINTR {continue}
		if errno != nil {errno^ = i32(code)}
		return 0, .Busy if code == .EWOULDBLOCK else .Failed
	}
	named: posix.stat_t
	if posix.lstat(cp, &named) != .OK {
		if errno != nil {errno^ = i32(posix.errno())}
		return 0, .Failed
	}
	if named.st_dev != st.st_dev || named.st_ino != st.st_ino {
		if errno != nil {errno^ = i32(posix.Errno.EAGAIN)}
		return 0, .Failed
	}
	lock := File_Lock(i32(fd)+1)
	if inherit && !lock_inherit(lock) {
		if errno != nil {errno^ = i32(posix.errno())}
		return 0, .Failed
	}
	locked = true
	return lock, .Locked
}

file_lock :: proc(path: string, shared, wait, inherit: bool, allocator: mem.Allocator) -> (File_Lock, Lock_Result) {
	return lock_fd(path, shared, wait, true, inherit, allocator)
}

file_unlock :: proc(lock: ^File_Lock) {
	if lock^ == 0 {return}
	posix.close(posix.FD(i32(lock^)-1))
	lock^ = 0
}

@(private)
lock_inherit :: proc(lock: File_Lock) -> bool {
	if lock == 0 {return false}
	for {
		if posix.fcntl(posix.FD(i32(lock)-1), .SETFD, c.int(0)) == 0 {return true}
		if posix.errno() != .EINTR {return false}
	}
}

@(private)
program_touch :: proc(lock: File_Lock, errno: ^i32 = nil) -> bool {
	if posix.futimens(posix.FD(i32(lock)-1), nil) == .OK {return true}
	if errno != nil {errno^ = i32(posix.errno())}
	return false
}

@(private)
program_mode :: proc(lock: File_Lock, errno: ^i32 = nil) -> bool {
	if posix.fchmod(posix.FD(i32(lock)-1), {.IRUSR, .IXUSR}) == .OK {return true}
	if errno != nil {errno^ = i32(posix.errno())}
	return false
}

@(private)
program_executable :: proc(lock: File_Lock) -> bool {
	st: posix.stat_t
	return posix.fstat(posix.FD(i32(lock)-1), &st) == .OK && .IXUSR in st.st_mode
}

@(private)
program_product :: proc(lock: File_Lock, name: string, fault: ^Program_Fault = nil, path := "") -> rule.Product {
	fd := posix.FD(i32(lock)-1)
	before, after: posix.stat_t
	if posix.fstat(fd, &before) != .OK {
		set_program_fault(fault, "stat", path, i32(posix.errno()))
		return {}
	}
	if before.st_size <= 0 {
		set_program_fault(fault, "hash", path, i32(posix.Errno.EINVAL))
		return {}
	}
	h: sha2.Context_256
	sha2.init_256(&h)
	sha2.update(&h, transmute([]byte)name)
	sha2.update(&h, {0})
	buf: [65536]byte
	offset: posix.off_t
	for offset < before.st_size {
		n := posix.pread(fd, &buf[0], uint(min(posix.off_t(len(buf)), before.st_size-offset)), offset)
		if n < 0 && posix.errno() == .EINTR {continue}
		if n <= 0 {
			set_program_fault(fault, "read", path, i32(posix.errno()) if n < 0 else STORE_IO)
			return {}
		}
		sha2.update(&h, buf[:n])
		offset += posix.off_t(n)
	}
	if posix.fstat(fd, &after) != .OK {
		set_program_fault(fault, "stat", path, i32(posix.errno()))
		return {}
	}
	if !rule.same_digest(stat_witness(before), stat_witness(after)) {
		set_program_fault(fault, "hash changed program", path, STORE_IO)
		return {}
	}
	return {finish_hash(&h), u64(offset)}
}

@(private)
program_size :: proc(lock: File_Lock) -> u64 {
	st: posix.stat_t
	if posix.fstat(posix.FD(i32(lock)-1), &st) != .OK || st.st_size <= 0 {return 0}
	return u64(st.st_size)
}

// lifetime: bytes borrow caller storage for the duration of the read.
@(private)
program_bytes :: proc(lock: File_Lock, name: string, bytes: []byte) -> rule.Product {
	fd := posix.FD(i32(lock)-1)
	before, after: posix.stat_t
	if posix.fstat(fd, &before) != .OK || before.st_size != posix.off_t(len(bytes)) {return {}}
	offset := 0
	for offset < len(bytes) {
		remaining := len(bytes)-offset
		n := posix.pread(fd, &bytes[offset], uint(remaining), posix.off_t(offset))
		if n < 0 && posix.errno() == .EINTR {continue}
		if n <= 0 {return {}}
		offset += int(n)
	}
	if posix.fstat(fd, &after) != .OK || !rule.same_digest(stat_witness(before), stat_witness(after)) {return {}}
	h: sha2.Context_256
	sha2.init_256(&h)
	sha2.update(&h, transmute([]byte)name)
	sha2.update(&h, {0})
	sha2.update(&h, bytes)
	return {finish_hash(&h), u64(offset)}
}

@(private)
STORE_NOENT :: i32(posix.Errno.ENOENT)
@(private)
STORE_NOMEM :: i32(posix.Errno.ENOMEM)
@(private)
STORE_NOTDIR :: i32(posix.Errno.ENOTDIR)
@(private)
STORE_IO :: i32(posix.Errno.EIO)
@(private)
STORE_OVERFLOW :: i32(posix.Errno.EOVERFLOW)

// core:os also normalizes several common POSIX errors.
@(private)
store_errno :: proc(err: os.Error) -> i32 {
	if n, ok := os.is_platform_error(err); ok {return n}
	switch err {
	case .Not_Exist: return STORE_NOENT
	case .Exist: return i32(posix.Errno.EEXIST)
	case .Timeout: return i32(posix.Errno.ETIMEDOUT)
	case .Broken_Pipe: return i32(posix.Errno.EPIPE)
	case .Invalid_File: return i32(posix.Errno.EBADF)
	case .Invalid_Dir: return STORE_NOTDIR
	case .Is_Dir: return i32(posix.Errno.EISDIR)
	case .Invalid_Path: return i32(posix.Errno.EINVAL)
	case io.Error.Permission_Denied: return i32(posix.Errno.EACCES)
	case io.Error.Unsupported: return i32(posix.Errno.ENOSYS)
	case mem.Allocator_Error.Out_Of_Memory: return STORE_NOMEM
	}
	return STORE_IO
}

// lifetime: the returned array and all names belong to allocator.
@(private)
store_names :: proc(path: string, allocator: mem.Allocator) -> ([dynamic]string, i32) {
	cp, err := strings.clone_to_cstring(path, allocator)
	if err != nil {return nil, STORE_NOMEM}
	defer delete(cp, allocator)
	fd := posix.open(cp, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
	if fd < 0 {return nil, i32(posix.errno())}
	dir := posix.fdopendir(fd)
	if dir == nil {
		errno := i32(posix.errno())
		posix.close(fd)
		return nil, errno
	}
	names: [dynamic]string
	names.allocator = allocator
	errno: i32
	for {
		posix.set_errno(posix.Errno(0))
		entry := posix.readdir(dir) // lifetime: the directory owns this entry until the next read.
		if entry == nil {
			errno = i32(posix.errno())
			break
		}
		name := string(cstring(&entry.d_name[0])) // lifetime: borrowed from entry until cloned.
		if name == "." || name == ".." {continue}
		saved, clone_err := strings.clone(name, allocator)
		if clone_err != nil {
			errno = STORE_NOMEM
			break
		}
		if _, append_err := append(&names, saved); append_err != nil {
			delete(saved, allocator)
			errno = STORE_NOMEM
			break
		}
	}
	if posix.closedir(dir) != .OK && errno == 0 {errno = i32(posix.errno())}
	if errno != 0 {
		store_names_delete(names, allocator)
		return nil, errno
	}
	return names, 0
}

// The returned metadata has no borrowed paths.
@(private)
store_stat :: proc(path: string, allocator: mem.Allocator) -> (os.File_Info, i32) {
	cp, err := strings.clone_to_cstring(path, allocator)
	if err != nil {return {}, STORE_NOMEM}
	defer delete(cp, allocator)
	st: posix.stat_t
	if posix.lstat(cp, &st) != .OK {return {}, i32(posix.errno())}
	kind := os.File_Type.Regular if posix.S_ISREG(st.st_mode) else .Directory if posix.S_ISDIR(st.st_mode) else .Undetermined
	return {type = kind, size = i64(st.st_size), modification_time = store_stat_time(st.st_mtim)}, 0
}

@(private)
store_free :: proc(path: string, allocator: mem.Allocator) -> (u64, bool) {
	cp, err := strings.clone_to_cstring(path, allocator)
	if err != nil {return 0, false}
	defer delete(cp, allocator)
	st: posix.statvfs_t
	if posix.statvfs(cp, &st) != .OK || st.f_frsize == 0 {return 0, false}
	blocks, size := u64(st.f_bavail), u64(st.f_frsize)
	if blocks > max(u64)/size {return max(u64), true}
	return blocks*size, true
}

@(private)
store_rename :: proc(from, to: string, allocator: mem.Allocator) -> i32 {
	src, src_err := strings.clone_to_cstring(from, allocator)
	if src_err != nil {return STORE_NOMEM}
	defer delete(src, allocator)
	dst, dst_err := strings.clone_to_cstring(to, allocator)
	if dst_err != nil {return STORE_NOMEM}
	defer delete(dst, allocator)
	return 0 if posix.rename(src, dst) == 0 else i32(posix.errno())
}

@(private)
program_last_use :: proc(lock: File_Lock) -> (time.Time, i32) {
	st: posix.stat_t
	if posix.fstat(posix.FD(i32(lock)-1), &st) != .OK {return {}, i32(posix.errno())}
	return store_stat_time(st.st_mtim), 0
}

@(private)
store_stat_time :: proc(at: posix.timespec) -> time.Time {
	ns := i128(at.tv_sec)*1_000_000_000 + i128(at.tv_nsec)
	return {_nsec = i64(clamp(ns, i128(min(i64)), i128(max(i64))))}
}
