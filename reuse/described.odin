package reuse

import "core:crypto/sha2"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import rule "rule"

INPUTS_LIMIT :: 256 * 1024

@(private = "file")
INPUTS_HEADER :: "raven-verify-inputs 1\nkey "

@(private = "file")
Described_Fact :: struct {
	name: string, // lifetime: borrowed from the capture.
	sum: [64]byte,
}

@(private)
input_name_valid :: proc(name: string) -> bool {
	if name == "" {return false}
	for b in transmute([]byte)name {
		if b < 32 || b == 127 {return false}
	}
	return true
}

// lifetime: c belongs to the caller. The returned description belongs to allocator.
capture_describe :: proc(c: ^Capture, key: rule.Digest, allocator: mem.Allocator) -> string {
	if c.failed {return ""}
	facts, err := make([]Described_Fact, len(c.facts), allocator)
	if err != nil {return ""}
	defer delete(facts, allocator)
	for fact, i in c.facts {
		name := fact.group if fact.group != "" else fact.tag
		if !input_name_valid(name) {return ""}
		h: sha2.Context_256
		sha2.init_256(&h)
		encode_fact(&h, fact.tag, fact.value)
		facts[i] = {name, hex_digest(finish_hash(&h))}
	}
	slice.sort_by(facts, proc(a, b: Described_Fact) -> bool {
		if a.name != b.name {return a.name < b.name}
		left, right := a.sum, b.sum
		return string(left[:]) < string(right[:])
	})
	size := len(INPUTS_HEADER) + 65 + 69
	for fact, i in facts {
		if i != 0 && fact.name == facts[i-1].name {continue}
		if len(fact.name) > INPUTS_LIMIT - size - 18 {return ""}
		size += 18 + len(fact.name)
	}
	buf, alloc_err := make([]byte, size, allocator)
	if alloc_err != nil {return ""}
	at := copy(buf, INPUTS_HEADER)
	wire := hex_digest(key)
	at += copy(buf[at:], wire[:])
	at += copy(buf[at:], "\n")
	for i := 0; i < len(facts); {
		name := facts[i].name
		h: sha2.Context_256
		sha2.init_256(&h)
		for i < len(facts) && facts[i].name == name {
			sha2.update(&h, facts[i].sum[:])
			i += 1
		}
		sum := hex_digest(finish_hash(&h))
		at += copy(buf[at:], sum[:16])
		at += copy(buf[at:], " ")
		at += copy(buf[at:], name)
		at += copy(buf[at:], "\n")
	}
	sum := hex_digest(content_digest(string(buf[:at])))
	at += copy(buf[at:], "sum ")
	at += copy(buf[at:], sum[:])
	copy(buf[at:], "\n")
	return string(buf)
}

@(private = "file")
description_body :: proc(text: string) -> (rule.Digest, string, bool) {
	minimum := len(INPUTS_HEADER) + 65 + 69
	if len(text) < minimum || len(text) > INPUTS_LIMIT || !strings.has_prefix(text, INPUTS_HEADER) {
		return {}, "", false
	}
	body, sum := text[:len(text)-69], text[len(text)-69:]
	if !strings.has_prefix(sum, "sum ") || sum[68] != '\n' {return {}, "", false}
	checksum, ok := parse_digest(sum[4:68])
	if !ok || !rule.same_digest(checksum, content_digest(body)) {return {}, "", false}
	start := len(INPUTS_HEADER)
	key, key_ok := parse_digest(body[start:start+64])
	return key, body[start+65:], key_ok && body[start+64] == '\n'
}

@(private = "file")
// lifetime: rest is the caller's cursor, borrowing the description buffer.
description_line :: proc(rest: ^string, previous: string) -> (name, sum: string, ok: bool) {
	if rest^ == "" {return "", "", true}
	line, end, after := strings.partition(rest^, "\n")
	rest^ = after
	if end == "" || len(line) < 18 || line[16] != ' ' {return "", "", false}
	for b in transmute([]byte)line[:16] {
		if !(b >= '0' && b <= '9') && !(b >= 'a' && b <= 'f') {return "", "", false}
	}
	name = line[17:]
	return name, line[:16], input_name_valid(name) && name > previous
}

@(private)
inputs_path :: proc(s: Store, label: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	wire := hex_digest(content_digest(label))
	return strings.concatenate({s.dir, "/last.", string(wire[:])}, allocator)
}

inputs_save :: proc(s: Store, label, text: string, allocator: mem.Allocator) -> Store_Error {
	if text == "" || s.dir == "" {return .Io}
	guard, status := record_store_lock(s, allocator)
	if status != .Locked {return .Io}
	defer file_unlock(&guard)
	path, err := inputs_path(s, label, allocator)
	if err != nil {return .Out_Of_Memory}
	temp, write_err := write_record_temp(s.dir, transmute([]byte)text, allocator)
	if write_err != .None {
		delete(path, allocator)
		return write_err
	}
	pending := Pending{temp, path, allocator}
	return store_publish(&pending)
}

// lifetime: the caller owns the result slice and each string, all from allocator.
inputs_difference :: proc(s: Store, label, now: string, allocator: mem.Allocator) -> ([]string, bool) {
	if s.dir == "" || now == "" {return nil, false}
	_, current, now_ok := description_body(now)
	if !now_ok {return nil, false}
	path, err := inputs_path(s, label, allocator)
	if err != nil {return nil, false}
	defer delete(path, allocator)
	buf, alloc_err := make([]byte, INPUTS_LIMIT, allocator)
	if alloc_err != nil {return nil, false}
	defer delete(buf, allocator)
	n, read_ok := read_record(path, buf, allocator)
	if !read_ok {return nil, false}
	key, old, old_ok := description_body(string(buf[:n]))
	if !old_ok || !inputs_live(s, key, allocator) {return nil, false}
	names, names_err := make([dynamic]string, allocator)
	if names_err != nil {return nil, false}
	defer {
		for name in names {delete(name, allocator)}
		delete(names)
	}
	a, ad, a_ok := description_line(&old, "")
	b, bd, b_ok := description_line(&current, "")
	for a_ok && b_ok && (a != "" || b != "") {
		take_a := a != "" && (b == "" || a <= b)
		take_b := b != "" && (a == "" || b <= a)
		if a != b || ad != bd {
			name, clone_err := strings.clone(a if take_a else b, allocator)
			if clone_err != nil {return nil, false}
			if _, push_err := append(&names, name); push_err != nil {
				delete(name, allocator)
				return nil, false
			}
		}
		if take_a {a, ad, a_ok = description_line(&old, a)}
		if take_b {b, bd, b_ok = description_line(&current, b)}
	}
	if !a_ok || !b_ok {return nil, false}
	result, result_err := make([]string, len(names), allocator)
	if result_err != nil {return nil, false}
	copy(result, names[:])
	clear(&names)
	return result, true
}

@(private = "file")
inputs_live :: proc(s: Store, key: rule.Digest, allocator: mem.Allocator) -> bool {
	record := store_lookup(s, key, allocator)
	return record.intact && rule.same_digest(record.key, key)
}

@(private)
prune_descriptions :: proc(s: Store, infos: []os.File_Info, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> Store_Error {
	buf, err := make([]byte, INPUTS_LIMIT, allocator)
	if err != nil {
		set_program_fault(fault, "allocate description buffer for", s.dir, STORE_NOMEM)
		return .Out_Of_Memory
	}
	defer delete(buf, allocator)
	outcome := Store_Error.None
	for info in infos {
		if info.type != .Regular || !strings.has_prefix(info.name, "last.") {continue}
		path, join_err := strings.concatenate({s.dir, "/", info.name}, allocator)
		if join_err != nil {
			set_program_fault(fault, "allocate description path in", s.dir, STORE_NOMEM)
			return .Out_Of_Memory
		}
		defer delete(path, allocator)
		n, read_ok := read_record(path, buf, allocator)
		if !read_ok {continue}
		key, _, ok := description_body(string(buf[:n]))
		if ok && !inputs_live(s, key, allocator) {
			if remove_regular_record(path, allocator, fault) != .None {outcome = .Io}
		}
	}
	return outcome
}
