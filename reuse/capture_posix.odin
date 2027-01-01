#+build !windows
package reuse

import "core:crypto/sha2"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import rule "rule"

@(private)
stat_witness :: proc(st: posix.stat_t) -> rule.Digest {
	fields := [5]u64{u64(st.st_dev), u64(st.st_ino), u64(st.st_size), u64(st.st_ctim.tv_sec), u64(st.st_ctim.tv_nsec)}
	return content_digest(string(mem.slice_to_bytes(fields[:])))
}

@(private)
directory_entry :: proc(fd: posix.FD, before: posix.stat_t, allocator: mem.Allocator) -> Entry {
	dir := posix.fdopendir(fd)
	if dir == nil {
		posix.close(fd)
		return {}
	}
	closed := false
	defer if !closed {posix.closedir(dir)}
	names, err := make([dynamic]string, allocator)
	if err != nil {return {}}
	defer delete(names)
	for {
		posix.set_errno(.NONE)
		entry := posix.readdir(dir)
		if entry == nil {
			if posix.errno() != .NONE {return {}}
			break
		}
		name := string(cstring(&entry.d_name[0]))
		if name == "." || name == ".." {continue}
		s, clone_err := strings.clone(name, allocator)
		if clone_err != nil {return {}}
		if _, push_err := append(&names, s); push_err != nil {return {}}
	}
	after: posix.stat_t
	stable := posix.fstat(fd, &after) == .OK && rule.same_digest(stat_witness(before), stat_witness(after))
	close_code := posix.closedir(dir)
	closed = true
	if !stable || close_code != .OK {return {}}
	out, alloc_err := make([]string, len(names), allocator)
	if alloc_err != nil {return {}}
	copy(out, names[:])
	slice.sort(out)
	return Entry{kind = .Directory, witness = stat_witness(before), names = out}
}

@(private)
capture_entry :: proc(path: string, text: bool, previous: Entry, project_root: string, allocator: mem.Allocator) -> Entry {
	cpath, err := strings.clone_to_cstring(path, allocator)
	if err != nil {return {}}
	defer delete(cpath, allocator)
	ancestry, linked := lexical_witness(cpath, path, project_root)
	fd := posix.open(cpath, {.NONBLOCK, .CLOEXEC})
	if fd < 0 {
		if posix.errno() == .ENOENT || posix.errno() == .ENOTDIR {
			// The closest existing ancestor witnesses a missing name.
			parent := path
			for {
				j := strings.last_index_byte(parent, '/')
				parent = "." if j < 0 else "/" if j == 0 else parent[:j]
				cp, pe := strings.clone_to_cstring(parent, allocator)
				if pe != nil {return {}}
				st: posix.stat_t
				code := posix.stat(cp, &st)
				delete(cp, allocator)
				if code == .OK {return Entry{kind = .Missing, witness = joined_witness(stat_witness(st), ancestry), linked = linked}}
				if parent == "." || parent == "/" {return {}}
			}
		}
		return {}
	}
	before: posix.stat_t
	if posix.fstat(fd, &before) != .OK {
		posix.close(fd)
		return {}
	}
	if posix.S_ISDIR(before.st_mode) {
		directory := directory_entry(fd, before, allocator)
		after_ancestry, _ := lexical_witness(cpath, path, project_root)
		if !rule.same_digest(ancestry, after_ancestry) {return {}}
		directory.linked = linked
		directory.witness = joined_witness(directory.witness, ancestry)
		return directory
	}
	closed := false
	defer if !closed {posix.close(fd)}
	if !posix.S_ISREG(before.st_mode) || before.st_size < 0 || u64(before.st_size) > u64(max(int)) {return {}}
	file_witness := stat_witness(before)
	witness := joined_witness(file_witness, ancestry)
	result := Entry{kind = .Regular, witness = witness, has_text = text, linked = linked}
	if !text && previous.kind == .Regular && rule.same_digest(witness, previous.witness) {
		result.digest = previous.digest
	} else {
		h: sha2.Context_256
		sha2.init_256(&h)
		data: []byte
		if text {
			data, err = make([]byte, int(before.st_size), allocator)
			if err != nil {return {}}
		}
		buf: [64 * 1024]byte
		total := 0
		for {
			n := posix.read(fd, raw_data(buf[:]), len(buf))
			if n < 0 && posix.errno() == .EINTR {continue}
			if n < 0 || int(n) > int(before.st_size) - total {return {}}
			if n == 0 {break}
			chunk := buf[:int(n)]
			sha2.update(&h, chunk)
			if text {copy(data[total:], chunk)}
			total += int(n)
		}
		if total != int(before.st_size) {return {}}
		result.text = string(data)
		result.digest = finish_hash(&h)
	}
	after: posix.stat_t
	stable := posix.fstat(fd, &after) == .OK && rule.same_digest(file_witness, stat_witness(after))
	close_code := posix.close(fd)
	closed = true
	after_ancestry, _ := lexical_witness(cpath, path, project_root)
	if !stable || close_code != .OK || !rule.same_digest(ancestry, after_ancestry) {return {}}
	return result
}


@(private)
joined_witness :: proc(a, b: rule.Digest) -> rule.Digest {
	left, right := digest_bytes(a), digest_bytes(b)
	h: sha2.Context_256
	sha2.init_256(&h)
	sha2.update(&h, left[:])
	sha2.update(&h, right[:])
	return finish_hash(&h)
}

// A descriptor identifies the object read. Record local ancestor directories and
// symlinks as well, since a rename can briefly make that object unreachable by its path.
@(private)
lexical_witness :: proc(path: cstring, spelling, project_root: string) -> (rule.Digest, bool) {
	linked := false
	h: sha2.Context_256
	sha2.init_256(&h)
	// lifetime: capture_entry owns the mutable nul-terminated clone throughout this call.
	bytes := ([^]byte)(path)
	for i in 1..=len(spelling) {
		last := i == len(spelling)
		if !last && spelling[i] != '/' {continue}
		saved := bytes[i]
		bytes[i] = 0
		st: posix.stat_t
		status := posix.lstat(path, &st)
		bytes[i] = saved
		if status != .OK {continue}
		prefix := spelling[:i]
		local := spelling[0] != '/' || (project_root != "" &&
			(prefix == project_root || (len(prefix) > len(project_root) &&
			 strings.has_prefix(prefix, project_root) && prefix[len(project_root)] == '/')))
		if posix.S_ISLNK(st.st_mode) && spelling[0] != '/' {linked = true}
		if posix.S_ISLNK(st.st_mode) || (!last && local) {
			witness := digest_bytes(stat_witness(st))
			sha2.update(&h, witness[:])
		}
	}
	return finish_hash(&h), linked
}

@(private)
foreign_thin_archive :: proc(path: string, allocator: mem.Allocator) -> bool {
	cp, err := strings.clone_to_cstring(path, allocator)
	if err != nil {return true}
	defer delete(cp, allocator)
	fd := posix.open(cp, {.NONBLOCK, .CLOEXEC})
	if fd < 0 {return true}
	defer posix.close(fd)
	header: [8]byte
	n := 0
	for n < len(header) {
		count := posix.read(fd, raw_data(header[n:]), uint(len(header)-n))
		if count < 0 && posix.errno() == .EINTR {continue}
		if count < 0 {return true}
		if count == 0 {break}
		n += int(count)
	}
	return string(header[:n]) == "!<thin>\n"
}
