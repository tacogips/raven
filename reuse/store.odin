package reuse

import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import rule "rule"

STORE_LIVE_SECONDS :: 7 * 24 * 3600
STORE_LIMIT :: 4096
RECORD_LIMIT :: 4096

Store :: struct {
	dir, origin: string, // lifetime: borrowed from the caller
}

Pending :: struct {
	// lifetime: Pending owns both paths until it is published or discarded.
	temp, final: string,
	allocator: mem.Allocator,
}

Store_Error :: enum {None, Io, Out_Of_Memory}

hex_digest :: proc(key: rule.Digest) -> [64]byte {
	bytes := digest_bytes(key)
	result: [64]byte
	alphabet := "0123456789abcdef"
	for x, i in bytes {
		result[2*i] = alphabet[x >> 4]
		result[2*i+1] = alphabet[x & 15]
	}
	return result
}

parse_digest :: proc(value: string) -> (rule.Digest, bool) {
	if len(value) != 64 {return {}, false}
	bytes: [32]byte
	if _, ok := hex.decode_into_buffer(transmute([]byte)value, bytes[:]); !ok {return {}, false}
	digest := bytes_digest(bytes)
	wire := hex_digest(digest)
	return digest, value == string(wire[:])
}

@(private)
record_path :: proc(s: Store, key: rule.Digest, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	wire := hex_digest(key)
	return strings.concatenate({s.dir, "/", string(wire[:])}, allocator)
}

@(private)
parse_record :: proc(text: string, origin: ^string = nil) -> (rule.Record, i64, rule.Product) {
	if len(text) > RECORD_LIMIT || len(text) < 69 {return {}, 0, {}}
	body, sum := text[:len(text)-69], text[len(text)-69:]
	if !strings.has_prefix(sum, "sum ") || sum[68] != '\n' {return {}, 0, {}}
	checksum, ok := parse_digest(sum[4:68])
	if !ok || !rule.same_digest(checksum, content_digest(body)) {return {}, 0, {}}
	rest := body
	header :: "raven-verify-record 1\nresult passed\nkey "
	if !strings.has_prefix(rest, header) {return {}, 0, {}}
	rest = rest[len(header):]
	key_text, key_end := strings.split_iterator(&rest, "\n")
	key, key_ok := parse_digest(key_text)
	if !key_end || !key_ok {return {}, 0, {}}
	part, part_end := strings.split_iterator(&rest, "\n")
	if !part_end || !strings.has_prefix(part, "part ") {return {}, 0, {}}
	for b in transmute([]byte)part {
		if b < 32 || b == 127 {return {}, 0, {}}
	}
	at, at_end := strings.split_iterator(&rest, "\n")
	if !at_end || !strings.has_suffix(body, "\n") || !strings.has_prefix(at, "at ") {return {}, 0, {}}
	at = at[3:]
	if at == "" {return {}, 0, {}}
	for b in transmute([]byte)at {
		if b < '0' || b > '9' {return {}, 0, {}}
	}
	seconds, valid := strconv.parse_i64(at, 10)
	if !valid {return {}, 0, {}}
	// lifetime: origin, when supplied, points to the caller's borrowed view of text.
	from := ""
	if strings.has_prefix(rest, "from ") {
		line, ended := strings.split_iterator(&rest, "\n")
		if !ended || len(line) == len("from ") {return {}, 0, {}}
		from = line[len("from "):]
		for b in transmute([]byte)from {
			if b < 32 || b == 127 {return {}, 0, {}}
		}
	}
	product: rule.Product
	if rest != "" {
		line, ended := strings.split_iterator(&rest, "\n")
		if !ended || rest != "" || !strings.has_prefix(line, "program ") {return {}, 0, {}}
		line = line[len("program "):]
		wire, separated := strings.split_iterator(&line, " ")
		digest, digest_ok := parse_digest(wire)
		if !separated || !digest_ok || line == "" || line[0] == '0' {return {}, 0, {}}
		for b in transmute([]byte)line {
			if b < '0' || b > '9' {return {}, 0, {}}
		}
		size, size_ok := strconv.parse_u64(line, 10)
		if !size_ok || size == 0 {return {}, 0, {}}
		product = {digest, size}
	}
	if origin != nil {origin^ = from}
	return rule.Record{true, rule.FORMAT, .Passed, key}, seconds, product
}

store_lookup :: proc(s: Store, key: rule.Digest, allocator: mem.Allocator) -> rule.Record {
	record, _ := store_lookup_program(s, key, allocator)
	return record
}

store_lookup_program :: proc(s: Store, key: rule.Digest, allocator: mem.Allocator) -> (rule.Record, rule.Product) {
	if s.dir == "" {return {}, {}}
	path, err := record_path(s, key, allocator)
	if err != nil {return {}, {}}
	defer delete(path, allocator)
	buf: [RECORD_LIMIT]byte
	n, ok := read_record(path, buf[:], allocator)
	if !ok {return {}, {}}
	record, _, product := parse_record(string(buf[:n]))
	return record, product
}

// lifetime: the returned origin is an owned copy in allocator.
store_lookup_from :: proc(s: Store, key: rule.Digest, allocator: mem.Allocator) -> (rule.Record, string) {
	if s.dir == "" {return {}, ""}
	path, err := record_path(s, key, allocator)
	if err != nil {return {}, ""}
	defer delete(path, allocator)
	buf: [RECORD_LIMIT]byte
	n, ok := read_record(path, buf[:], allocator)
	if !ok {return {}, ""}
	origin: string
	record, _, _ := parse_record(string(buf[:n]), &origin)
	if !record.intact || !rule.same_digest(record.key, key) {return {}, ""}
	from, alloc_err := strings.clone(origin, allocator)
	return record, "" if alloc_err != nil else from
}

@(private)
record_store_lock :: proc(s: Store, allocator: mem.Allocator) -> (File_Lock, Lock_Result) {
	if s.origin == "" {return 0, .Locked}
	return store_lock({dir = s.dir}, allocator)
}

// lifetime: keys and used belong to the caller. No result is usable before its record is touched.
store_use :: proc(s: Store, keys: []rule.Digest, used: []bool, allocator: mem.Allocator) -> Store_Error {
	for &hit in used {hit = false}
	if s.dir == "" || s.origin == "" || len(keys) != len(used) {return .Io}
	guard, status := record_store_lock(s, allocator)
	if status != .Locked {return .Io}
	defer file_unlock(&guard)
	complete := false
	defer if !complete {for &hit in used {hit = false}}
	for key, i in keys {
		path, err := record_path(s, key, allocator)
		if err != nil {return .Out_Of_Memory}
		defer delete(path, allocator)
		buf: [RECORD_LIMIT]byte
		n, ok := read_record(path, buf[:], allocator)
		if !ok {continue}
		record, _, _ := parse_record(string(buf[:n]))
		if record.intact && rule.same_digest(record.key, key) {
			lock, locked := lock_fd(path, true, false, false, false, allocator)
			if locked != .Locked {return .Io}
			touched := program_touch(lock)
			file_unlock(&lock)
			if !touched {return .Io}
			used[i] = true
		}
	}
	complete = true
	return .None
}

store_put :: proc(s: Store, r: rule.Record, label: string, allocator: mem.Allocator) -> Store_Error {
	guard, status := record_store_lock(s, allocator)
	if status != .Locked {return .Io}
	defer file_unlock(&guard)
	pending, err := store_begin(s, r, label, allocator)
	if err != .None {return err}
	return store_publish(&pending)
}

store_begin :: proc(s: Store, r: rule.Record, label: string, allocator: mem.Allocator, program: rule.Product = {}, fault: ^Program_Fault = nil) -> (Pending, Store_Error) {
	if !r.intact || r.format != rule.FORMAT || r.outcome != .Passed || s.dir == "" ||
	   len(label) > RECORD_LIMIT-256-(94 if program.size > 0 else 0) {
		set_program_fault(fault, "encode record in", s.dir, STORE_IO)
		return {}, .Io
	}
	if err := os.make_directory_all(s.dir); err != nil && !os.is_directory(s.dir) {
		set_program_fault(fault, "create record directory", s.dir, store_errno(err))
		return {}, .Io
	}
	clean: [RECORD_LIMIT-256]byte
	for b, i in transmute([]byte)label {
		clean[i] = '?' if b < 32 || b == 127 else b
	}
	wire := hex_digest(r.key)
	encoded: [RECORD_LIMIT]byte
	body := fmt.bprintf(encoded[:], "raven-verify-record 1\nresult passed\nkey %s\npart %s\nat %d\n",
		string(wire[:]), string(clean[:len(label)]), time.to_unix_seconds(time.now()))
	if s.origin != "" && len(s.origin) <= len(encoded)-len(body)-69-6-(94 if program.size > 0 else 0) {
		offset := len(body)
		copy(encoded[offset:], "from ")
		for b, i in transmute([]byte)s.origin {
			encoded[offset+5+i] = '?' if b < 32 || b == 127 else b
		}
		end := offset+5+len(s.origin)
		encoded[end] = '\n'
		body = string(encoded[:end+1])
	}
	if program.size > 0 {
		digest := hex_digest(program.digest)
		line := fmt.bprintf(encoded[len(body):], "program %s %d\n", string(digest[:]), program.size)
		body = string(encoded[:len(body)+len(line)])
	}
	checksum := hex_digest(content_digest(body))
	suffix := fmt.bprintf(encoded[len(body):], "sum %s\n", string(checksum[:]))
	final, err := record_path(s, r.key, allocator)
	if err != nil {
		set_program_fault(fault, "allocate record path in", s.dir, STORE_NOMEM)
		return {}, .Out_Of_Memory
	}
	temp, temp_err := write_record_temp(s.dir, encoded[:len(body)+len(suffix)], allocator, fault)
	if temp_err != .None {
		delete(final, allocator)
		return {}, temp_err
	}
	return Pending{temp, final, allocator}, .None
}

store_publish :: proc(p: ^Pending, fault: ^Program_Fault = nil) -> Store_Error {
	if p.temp == "" {return .None}
	if !replace_record(p.temp, p.final, p.allocator, fault) {
		store_discard(p)
		return .Io
	}
	delete(p.temp, p.allocator)
	delete(p.final, p.allocator)
	p^ = {}
	return .None
}

store_discard :: proc(p: ^Pending) {
	if p.temp == "" {return}
	os.remove(p.temp)
	delete(p.temp, p.allocator)
	delete(p.final, p.allocator)
	p^ = {}
}

store_drop :: proc(s: Store, key: rule.Digest) -> Store_Error {
	guard, status := record_store_lock(s, context.temp_allocator)
	if status != .Locked {return .Io}
	defer file_unlock(&guard)
	path, err := record_path(s, key, context.temp_allocator)
	if err != nil {return .Out_Of_Memory}
	defer delete(path, context.temp_allocator)
	return remove_regular_record(path, context.temp_allocator)
}

@(private)
Prune_Entry :: struct {
	path: string,
	protected: bool,
	at: i64,
}

store_prune :: proc(s: Store, keep: []rule.Digest, limit: int, allocator: mem.Allocator) -> Store_Error {
	guard, status := record_store_lock(s, allocator)
	if status != .Locked {return .Io}
	defer file_unlock(&guard)
	return prune_records_locked(s, keep, limit, allocator)
}

@(private)
prune_records_locked :: proc(s: Store, keep: []rule.Digest, limit: int, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> Store_Error {
	infos, err := os.read_directory_by_path(s.dir, -1, allocator)
	if err == .Not_Exist {return .None}
	if err != nil {
		set_program_fault(fault, "list records in", s.dir, store_errno(err))
		return .Io
	}
	defer os.file_info_slice_delete(infos, allocator)
	candidates, alloc_err := make([dynamic]Prune_Entry, allocator)
	if alloc_err != nil {
		set_program_fault(fault, "allocate record list for", s.dir, STORE_NOMEM)
		return .Out_Of_Memory
	}
	defer {
		for entry in candidates {delete(entry.path, allocator)}
		delete(candidates)
	}
	outcome := Store_Error.None
	now := time.to_unix_seconds(time.now())
	for info in infos {
		if info.type != .Regular {continue}
		temp := strings.has_prefix(info.name, ".new.")
		key, ok := parse_digest(info.name)
		if !temp && !ok {continue}
		path, join_err := strings.concatenate({s.dir, "/", info.name}, allocator)
		if join_err != nil {
			set_program_fault(fault, "allocate record path in", s.dir, STORE_NOMEM)
			return .Out_Of_Memory
		}
		if temp {
			if time.to_unix_seconds(info.modification_time) < now - 3600 {
				if remove_regular_record(path, allocator, fault) != .None {outcome = .Io}
			}
			delete(path, allocator)
			continue
		}
		buf: [RECORD_LIMIT]byte
		n, read_ok := read_record(path, buf[:], allocator)
		at: i64 = -1
		if read_ok {
			record, recorded_at, _ := parse_record(string(buf[:n]))
			if record.intact && rule.same_digest(record.key, key) {at = recorded_at}
		}
		protected := false
		if at >= 0 || s.origin != "" {
			for saved in keep {
				if rule.same_digest(saved, key) {protected = true; break}
			}
		}
		if s.origin != "" {
			at = time.to_unix_seconds(info.modification_time)
			protected = protected || at >= now - STORE_LIVE_SECONDS
		}
		if _, push_err := append(&candidates, Prune_Entry{path, protected, at}); push_err != nil {
			set_program_fault(fault, "allocate record list for", s.dir, STORE_NOMEM)
			delete(path, allocator)
			return .Out_Of_Memory
		}
	}
	if len(candidates) <= limit {return outcome}
	slice.sort_by(candidates[:], proc(a, b: Prune_Entry) -> bool {
		if a.protected != b.protected {return !a.protected}
		if a.at != b.at {return a.at < b.at}
		return a.path < b.path
	})
	remaining := len(candidates)
	for entry in candidates {
		if s.origin != "" && entry.protected {break}
		if remaining <= (limit if entry.protected else limit*3/4) {break}
		if remove_regular_record(entry.path, allocator, fault) != .None {outcome = .Io}
		remaining -= 1
	}
	if remaining < len(candidates) {
		if desc_err := prune_descriptions(s, infos, allocator, fault); desc_err != .None {return desc_err}
	}
	return outcome
}
