// Publication of the raven-written directories; files a user names are written by
// cli/publish.odin (another contract, docs/migration/raven-native.md 14.4). Invariants: a file is replaced or removed only
// when the manifest records its content; every file raven writes is recorded first; a file
// becomes visible complete, by rename in its directory. See docs/migration/raven-init.md.
package support

import "base:runtime"
import "core:crypto/sha2"
import "core:io"
import "core:math/rand"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"

Error :: enum {
	None,
	Out_Of_Memory,
	Unreadable,
	Changed,
	Write_Failed,
}

Kind :: enum {
	Absent,
	Regular,
	Other,
} // Other: link, directory, FIFO, device

Seen :: struct {
	kind: Kind,
	hash: Hash,
} // hash only for Regular

Verdict :: enum {
	Keep,
	Create,
	Update,
	Remove,
	Refuse,
}

Step_Kind :: enum {
	Make_Directory,
	Record_Intent,
	Write,
	Remove,
	Record_Final,
}

Step :: struct {
	kind:     Step_Kind,
	name:     string, // one path component, "" for the directory
	data:     []byte, // file or manifest text
	expected: Seen, // what the plan saw
	update:   bool, // Write replaces a file
}

Refusal :: struct {
	name, reason: string,
}

// lifetime: steps, refusals, names and manifest texts live in the allocator passed to
// plan_directory. Step.data of a Write borrows from the files passed in, which must outlive the plan.
Plan :: struct {
	steps:      []Step,
	refusals:   []Refusal, // not empty: steps is empty
	unfinished: bool, // the manifest is in state "writing"
}

MANIFEST :: ".raven-support"
MANIFEST_LIMIT :: 64 * 1024
TEMP_PREFIX :: ".raven-new."

NOT_OURS :: "not written by raven init; move the directory out of the project"
NOT_A_DIRECTORY :: "not a directory"
UNREADABLE_MANIFEST :: "unreadable manifest"
MANIFEST_TOO_LARGE :: "manifest exceeds size limit"
EDITED :: "changed or not written by raven init; move it away"

// Pure. wanted is nil when this release does not ship the file.
decide :: proc(seen: Seen, wanted: Maybe(Hash), recorded: []Hash) -> Verdict {
	want, shipped := wanted.?
	switch seen.kind {
	case .Absent:
		return .Create if shipped else .Keep
	case .Regular:
		if shipped && seen.hash == want {return .Keep}
		for h in recorded {
			if h == seen.hash {return .Update if shipped else .Remove}
		}
		return .Refuse
	case .Other:
		return .Refuse
	}
	return .Refuse
}

// ------------------------------------------------------------------ manifest

@(private)
Entry :: struct {
	name: string,
	hash: Hash,
}

@(private)
Manifest :: struct {
	writing: bool,
	entries: []Entry,
}

@(private)
valid_name :: proc(name: string) -> bool {
	if name == "" || name == "." || name == ".." || name == MANIFEST {return false}
	for c in transmute([]byte)name {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '.', '_', '-':
		case:
			return false
		}
	}
	return true
}

@(private)
hex_value :: proc(c: byte) -> (byte, bool) {
	switch c {
	case '0' ..= '9':
		return c - '0', true
	case 'a' ..= 'f':
		return c - 'a' + 10, true
	}
	return 0, false
}

@(private)
parse_hash :: proc(text: string) -> (h: Hash, ok: bool) {
	if len(text) != 64 {return {}, false}
	for i in 0 ..< 32 {
		hi, hi_ok := hex_value(text[2 * i])
		lo, lo_ok := hex_value(text[2 * i + 1])
		if !hi_ok || !lo_ok {return {}, false}
		h[i] = hi << 4 | lo
	}
	return h, true
}

// Entry names borrow from text. ok is false for anything that is not a manifest.
@(private)
parse_manifest :: proc(text: string, allocator: mem.Allocator) -> (m: Manifest, ok: bool, err: Error) {
	if len(text) > MANIFEST_LIMIT || !strings.has_suffix(text, "\n") {return {}, false, .None}
	rest := text[:len(text) - 1]
	header, state: string
	header, rest = cut_line(rest)
	state, rest = cut_line(rest)
	if header != "raven-support 1" || (state != "state ready" && state != "state writing") {return {}, false, .None}
	entries, make_err := make([dynamic]Entry, allocator)
	if make_err != nil {return {}, false, .Out_Of_Memory}
	for len(rest) > 0 {
		line: string
		line, rest = cut_line(rest)
		if len(line) < 66 || line[64] != ' ' {return {}, false, .None}
		hash, hash_ok := parse_hash(line[:64])
		if !hash_ok || !valid_name(line[65:]) {return {}, false, .None}
		if _, e := append(&entries, Entry{line[65:], hash}); e != nil {return {}, false, .Out_Of_Memory}
	}
	return {state == "state writing", entries[:]}, true, .None
}

@(private)
cut_line :: proc(s: string) -> (line, rest: string) {
	i := strings.index_byte(s, '\n')
	if i < 0 {return s, ""}
	return s[:i], s[i + 1:]
}

@(private)
entry_less :: proc(a, b: Entry) -> bool {
	if a.name != b.name {return a.name < b.name}
	x, y := a.hash, b.hash
	for i in 0 ..< 32 {
		if x[i] != y[i] {return x[i] < y[i]}
	}
	return false
}

// lifetime: the caller owns out, with room for two digits per byte.
@(private)
hex_into :: proc(out, bytes: []byte) {
	digits := "0123456789abcdef"
	for b, i in bytes {
		out[2 * i], out[2 * i + 1] = digits[b >> 4], digits[b & 15]
	}
}

// lifetime: the caller owns the 16-byte suffix.
@(private)
random_name :: proc(out: []byte) {
	random := u64be(rand.uint64())
	bytes := transmute([8]byte)random
	hex_into(out, bytes[:])
}

// Sorts entries in place and renders them; duplicates are written once.
@(private)
manifest_text :: proc(writing: bool, entries: []Entry, allocator: mem.Allocator) -> (text: []byte, err: Error) {
	slice.sort_by(entries, entry_less)
	out, make_err := make([dynamic]byte, allocator)
	if make_err != nil {return nil, .Out_Of_Memory}
	if _, e := append(&out, "raven-support 1\nstate "); e != nil {return nil, .Out_Of_Memory}
	if _, e := append(&out, "writing\n" if writing else "ready\n"); e != nil {return nil, .Out_Of_Memory}
	for &entry, i in entries {
		if i > 0 && entry == entries[i - 1] {continue}
		hex: [65]byte
		hex_into(hex[:64], entry.hash[:])
		hex[64] = ' '
		if _, e := append(&out, string(hex[:])); e != nil {return nil, .Out_Of_Memory}
		if _, e := append(&out, entry.name); e != nil {return nil, .Out_Of_Memory}
		if _, e := append(&out, "\n"); e != nil {return nil, .Out_Of_Memory}
	}
	return out[:], .None // safety: released only with the whole allocator, never by delete
}

// ------------------------------------------------------------------ files

@(private)
os_error :: proc(err: os.Error, other: Error) -> Error {
	if e, is_alloc := err.(runtime.Allocator_Error); is_alloc && e != .None {return .Out_Of_Memory}
	return other
}

@(private)
not_exist :: proc(err: os.Error) -> bool {
	e, ok := err.(os.General_Error)
	return ok && e == .Not_Exist
}

@(private)
join :: proc(dir, name: string, allocator: mem.Allocator) -> (string, Error) {
	out, err := strings.concatenate({dir, "/", name}, allocator)
	if err != nil {return "", .Out_Of_Memory}
	return out, .None
}

// Kind of the entry at path, without following a link.
@(private)
entry_kind :: proc(path: string, allocator: mem.Allocator) -> (kind: Kind, directory: bool, err: Error) {
	info, stat_err := os.lstat(path, allocator)
	if stat_err != nil {
		if not_exist(stat_err) {return .Absent, false, .None}
		return .Other, false, os_error(stat_err, .Unreadable)
	}
	defer os.file_info_delete(info, allocator)
	if info.type == .Regular {return .Regular, false, .None}
	return .Other, info.type == .Directory, .None
}

// Reads the regular file at path. Anything else is never opened for reading content: the
// open does not block on a FIFO that replaced the file meanwhile. limit < 0 hashes only.
@(private)
read_regular :: proc(path: string, limit: int, allocator: mem.Allocator) -> (seen: Seen, data: []byte, too_big: bool, err: Error) {
	kind, _, kind_err := entry_kind(path, allocator)
	if kind_err != .None {return {kind = .Other}, nil, false, kind_err}
	if kind != .Regular {return {kind = kind}, nil, false, .None}
	f, open_err := os.open(path, {.Read, .Non_Blocking})
	if open_err != nil {return {kind = .Other}, nil, false, os_error(open_err, .Unreadable)}
	defer os.close(f)
	info, stat_err := os.fstat(f, allocator)
	if stat_err != nil {return {kind = .Other}, nil, false, os_error(stat_err, .Unreadable)}
	regular := info.type == .Regular
	os.file_info_delete(info, allocator)
	if !regular {return {kind = .Other}, nil, false, .None}

	buffer: []byte
	if limit >= 0 {
		made, make_err := make([]byte, limit + 1, allocator)
		if make_err != nil {return {kind = .Other}, nil, false, .Out_Of_Memory}
		buffer = made
	}
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	total := 0
	chunk: [4096]byte
	for {
		n, read_err := os.read(f, chunk[:])
		if n > 0 {
			sha2.update(&ctx, chunk[:n])
			if limit >= 0 {
				if total + n > len(buffer) {
					too_big = true
				} else {
					copy(buffer[total:], chunk[:n])
				}
			}
			total += n
		}
		if read_err != nil {
			if e, is_io := read_err.(io.Error); is_io && e == .EOF {break}
			return {kind = .Other}, nil, false, .Unreadable
		}
		if n == 0 {break}
	}
	seen.kind = .Regular
	sha2.final(&ctx, seen.hash[:])
	if limit >= 0 {
		if total > limit {too_big = true}
		if !too_big {data = buffer[:total]}
	}
	return seen, data, too_big, .None
}

// Writes data to a new file (O_EXCL, mode 0644) and closes it; removes it on every failure.
@(private)
write_new :: proc(path: string, data: []byte) -> (Error, os.Error) {
	f, open_err := os.open(path, {.Write, .Create, .Excl}, {.Read_User, .Write_User, .Read_Group, .Read_Other})
	if open_err != nil {return .Write_Failed, open_err}
	written := 0
	write_err: os.Error
	for written < len(data) {
		n, e := os.write(f, data[written:])
		written += max(n, 0)
		if e != nil {
			write_err = e
			break
		}
		if n <= 0 {
			write_err = io.Error.Short_Write
			break
		}
	}
	close_err := os.close(f)
	if write_err == nil {write_err = close_err}
	if write_err != nil {
		os.remove(path)
		return .Write_Failed, write_err
	}
	return .None, nil
}

// Replaces dir/name with data through a temporary file in dir.
@(private)
replace :: proc(dir, name: string, data: []byte) -> (Error, os.Error) {
	temp: [len(TEMP_PREFIX) + 16]byte
	copy(temp[:], TEMP_PREFIX)
	random_name(temp[len(TEMP_PREFIX):])
	arena: [8192]byte
	a: mem.Arena
	mem.arena_init(&a, arena[:])
	temp_path, err := join(dir, string(temp[:]), mem.arena_allocator(&a))
	if err != .None {return err, nil}
	target, target_err := join(dir, name, mem.arena_allocator(&a))
	if target_err != .None {return target_err, nil}
	if code, os_err := write_new(temp_path, data); code != .None {return code, os_err}
	if rename_err := os.rename(temp_path, target); rename_err != nil {
		os.remove(temp_path)
		return .Write_Failed, rename_err
	}
	return .None, nil
}

// ------------------------------------------------------------------ plan

@(private)
refuse_directory :: proc(reason: string, allocator: mem.Allocator) -> (Plan, Error) {
	refusals, err := make([]Refusal, 1, allocator)
	if err != nil {return {}, .Out_Of_Memory}
	refusals[0] = {"", reason}
	return {refusals = refusals}, .None
}

@(private)
find_file :: proc(files: []File, name: string) -> (File, bool) {
	idx, found := slice.binary_search_by(files, name, proc(f: File, target: string) -> slice.Ordering {
		return slice.cmp(f.path, target)
	})
	if !found {return {}, false}
	return files[idx], true
}

// Plans the steps that turn dir into exactly `files`. Nothing is written.
plan_directory :: proc(dir: string, files: []File, allocator: mem.Allocator) -> (plan: Plan, err: Error) {
	steps, steps_err := make([dynamic]Step, allocator)
	refusals, refusals_err := make([dynamic]Refusal, allocator)
	if steps_err != nil || refusals_err != nil {return {}, .Out_Of_Memory}

	info, stat_err := os.lstat(dir, allocator)
	absent := false
	if stat_err != nil {
		if !not_exist(stat_err) {return {}, os_error(stat_err, .Unreadable)}
		absent = true
	} else {
		is_dir := info.type == .Directory
		os.file_info_delete(info, allocator)
		if !is_dir {return refuse_directory(NOT_A_DIRECTORY, allocator)}
	}

	names, names_err := make([dynamic]string, allocator)
	if names_err != nil {return {}, .Out_Of_Memory}
	manifest: Manifest
	have_manifest := false
	manifest_bytes: []byte
	if !absent {
		// Names before the manifest: files exist only after an intent was recorded.
		infos, list_err := os.read_directory_by_path(dir, -1, allocator)
		if list_err != nil {return {}, os_error(list_err, .Unreadable)}
		for entry in infos {
			name, clone_err := strings.clone(entry.name, allocator)
			if clone_err != nil {return {}, .Out_Of_Memory}
			if _, e := append(&names, name); e != nil {return {}, .Out_Of_Memory}
		}
		path, join_err := join(dir, MANIFEST, allocator)
		if join_err != .None {return {}, join_err}
		seen, data, too_big, read_err := read_regular(path, MANIFEST_LIMIT, allocator)
		if read_err != .None {return {}, read_err}
		if seen.kind == .Regular && !too_big {
			parsed, ok, parse_err := parse_manifest(string(data), allocator)
			if parse_err != .None {return {}, parse_err}
			if ok {
				manifest, have_manifest, manifest_bytes = parsed, true, data
			}
		}
		if !have_manifest {
			if seen.kind != .Absent {
				refusals_one, e := make([]Refusal, 1, allocator)
				if e != nil {return {}, .Out_Of_Memory}
				refusals_one[0] = {MANIFEST, UNREADABLE_MANIFEST}
				return {refusals = refusals_one}, .None
			}
			for name in names {
				if !strings.has_prefix(name, TEMP_PREFIX) && name != ".DS_Store" {
					return refuse_directory(NOT_OURS, allocator)
				}
			}
		}
	}

	// Union of shipped and recorded names, sorted; unknown *.odin entries join it.
	union_names, union_err := make([dynamic]string, allocator)
	if union_err != nil {return {}, .Out_Of_Memory}
	for f in files {
		if _, e := append(&union_names, f.path); e != nil {return {}, .Out_Of_Memory}
	}
	for entry in manifest.entries {
		if _, e := append(&union_names, entry.name); e != nil {return {}, .Out_Of_Memory}
	}
	for name in names {
		if strings.has_suffix(name, ".odin") {
			if _, e := append(&union_names, name); e != nil {return {}, .Out_Of_Memory}
		}
	}
	slice.sort(union_names[:])

	changes, changes_err := make([dynamic]Step, allocator)
	if changes_err != nil {return {}, .Out_Of_Memory}
	recorded, recorded_err := make([dynamic]Hash, allocator)
	if recorded_err != nil {return {}, .Out_Of_Memory}
	for name, i in union_names {
		if i > 0 && union_names[i - 1] == name {continue}
		seen: Seen
		if !absent {
			path, join_err := join(dir, name, allocator)
			if join_err != .None {return {}, join_err}
			found, _, _, read_err := read_regular(path, -1, allocator)
			if read_err != .None {return {}, read_err}
			seen = found
		}
		clear(&recorded)
		for entry in manifest.entries {
			if entry.name == name {
				if _, e := append(&recorded, entry.hash); e != nil {return {}, .Out_Of_Memory}
			}
		}
		file, shipped := find_file(files, name)
		wanted: Maybe(Hash)
		if shipped {wanted = hash_bytes(file.data)}
		step: Step
		switch decide(seen, wanted, recorded[:]) {
		case .Keep:
			continue
		case .Create:
			step = {.Write, name, file.data, seen, false}
		case .Update:
			step = {.Write, name, file.data, seen, true}
		case .Remove:
			step = {.Remove, name, nil, seen, false}
		case .Refuse:
			if _, e := append(&refusals, Refusal{name, EDITED}); e != nil {return {}, .Out_Of_Memory}
			continue
		}
		if _, e := append(&changes, step); e != nil {return {}, .Out_Of_Memory}
	}
	if len(refusals) > 0 {return {refusals = refusals[:]}, .None}

	entries, entries_err := make([dynamic]Entry, allocator)
	if entries_err != nil {return {}, .Out_Of_Memory}
	for f in files {
		if _, e := append(&entries, Entry{f.path, hash_bytes(f.data)}); e != nil {return {}, .Out_Of_Memory}
	}
	final_text, final_err := manifest_text(false, entries[:], allocator)
	if final_err != .None {return {}, final_err}
	if len(final_text) > MANIFEST_LIMIT {return refuse_directory(MANIFEST_TOO_LARGE, allocator)}

	if absent {
		if _, e := append(&steps, Step{kind = .Make_Directory}); e != nil {return {}, .Out_Of_Memory}
	}
	if len(changes) > 0 {
		intent, intent_err := make([dynamic]Entry, allocator)
		if intent_err != nil {return {}, .Out_Of_Memory}
		for entry in manifest.entries {
			if _, e := append(&intent, entry); e != nil {return {}, .Out_Of_Memory}
		}
		for f in files {
			if _, e := append(&intent, Entry{f.path, hash_bytes(f.data)}); e != nil {return {}, .Out_Of_Memory}
		}
		intent_text, text_err := manifest_text(true, intent[:], allocator)
		if text_err != .None {return {}, text_err}
		if len(intent_text) > MANIFEST_LIMIT {return refuse_directory(MANIFEST_TOO_LARGE, allocator)}
		if _, e := append(&steps, Step{kind = .Record_Intent, name = MANIFEST, data = intent_text}); e != nil {return {}, .Out_Of_Memory}
		for step in changes {
			if _, e := append(&steps, step); e != nil {return {}, .Out_Of_Memory}
		}
		if _, e := append(&steps, Step{kind = .Record_Final, name = MANIFEST, data = final_text}); e != nil {return {}, .Out_Of_Memory}
	} else if string(manifest_bytes) != string(final_text) {
		if _, e := append(&steps, Step{kind = .Record_Final, name = MANIFEST, data = final_text}); e != nil {return {}, .Out_Of_Memory}
	}
	return {steps = steps[:], unfinished = have_manifest && manifest.writing}, .None
}

// ------------------------------------------------------------------ apply

apply_step :: proc(dir: string, step: Step) -> (Error, os.Error) {
	buffer: [8192]byte
	arena: mem.Arena
	mem.arena_init(&arena, buffer[:])
	allocator := mem.arena_allocator(&arena)
	if step.kind == .Make_Directory {
		make_err := os.make_directory(dir)
		if make_err == nil {return .None, nil}
		kind, is_dir, kind_err := entry_kind(dir, allocator)
		if kind_err == .None && kind == .Other && is_dir {return .None, nil}
		return .Write_Failed, make_err
	}
	path, join_err := join(dir, step.name, allocator)
	if join_err != .None {return join_err, nil}
	seen, _, _, read_err := read_regular(path, -1, allocator)
	if read_err != .None {return read_err, nil}
	switch step.kind {
	case .Make_Directory:
	case .Write:
		if seen.kind == .Regular && seen.hash == hash_bytes(step.data) {return .None, nil}
		if seen.kind != step.expected.kind || (seen.kind == .Regular && seen.hash != step.expected.hash) {
			return .Changed, nil
		}
		return replace(dir, step.name, step.data)
	case .Remove:
		if seen.kind == .Absent {return .None, nil}
		if seen.kind != step.expected.kind || seen.hash != step.expected.hash {return .Changed, nil}
		if remove_err := os.remove(path); remove_err != nil && !not_exist(remove_err) {
			return .Write_Failed, remove_err
		}
		return .None, nil
	case .Record_Intent, .Record_Final:
		if seen.kind == .Other {return .Changed, nil}
		if seen.kind == .Regular && seen.hash == hash_bytes(step.data) {return .None, nil}
		return replace(dir, step.name, step.data)
	}
	return .None, nil
}

// ------------------------------------------------------------------ tool tree

// Compares the published tree with files. bad is the first difference, relative to dir.
@(private)
verify_tree :: proc(dir: string, files: []File, allocator: mem.Allocator) -> (bad: string, err: Error) {
	kind, is_dir, kind_err := entry_kind(dir, allocator)
	if kind_err != .None {return "", kind_err}
	if kind != .Other || !is_dir {return ".", .Changed}
	for f in files {
		path, join_err := join(dir, f.path, allocator)
		if join_err != .None {return "", join_err}
		seen, _, _, read_err := read_regular(path, -1, allocator)
		if read_err != .None {return "", read_err}
		if seen.kind != .Regular || seen.hash != hash_bytes(f.data) {return f.path, .Changed}
	}
	return extra_sources(dir, "", files, allocator)
}

// An unknown *.odin entry would join a package.
@(private)
extra_sources :: proc(dir, prefix: string, files: []File, allocator: mem.Allocator) -> (bad: string, err: Error) {
	infos, list_err := os.read_directory_by_path(dir, -1, allocator)
	if list_err != nil {return "", os_error(list_err, .Unreadable)}
	for info in infos {
		rel, rel_err := strings.concatenate({prefix, info.name}, allocator)
		if rel_err != nil {return "", .Out_Of_Memory}
		full, join_err := join(dir, info.name, allocator)
		if join_err != .None {return "", join_err}
		if info.type == .Directory {
			sub, sub_err := strings.concatenate({rel, "/"}, allocator)
			if sub_err != nil {return "", .Out_Of_Memory}
			if found, e := extra_sources(full, sub, files, allocator); e != .None {return found, e}
		} else if strings.has_suffix(info.name, ".odin") {
			if _, known := find_file(files, rel); !known {return rel, .Changed}
		}
	}
	return "", .None
}

// Makes parent/.new.<16 random hex digits>. The path is allocated before the directory
// exists: os.make_directory_temp leaves the directory behind when its last allocation fails.
@(private)
make_temp_directory :: proc(parent: string, allocator: mem.Allocator) -> (path: string, err: Error) {
	PREFIX :: ".new."
	name: [len(PREFIX) + 16]byte
	copy(name[:], PREFIX)
	full, join_err := join(parent, string(name[:]), allocator)
	if join_err != .None {return "", join_err}
	// full is a fresh allocation: its last 16 bytes are filled in for each attempt.
	suffix := transmute([]byte)full[len(full) - 16:]
	for _ in 0 ..< 100 {
		random_name(suffix)
		make_err := os.make_directory(full)
		if make_err == nil {return full, .None}
		if e, ok := make_err.(os.General_Error); !ok || e != .Exist {return "", os_error(make_err, .Write_Failed)}
	}
	return "", .Write_Failed
}

// Publishes files as parent/<16 hex digits> with one directory rename, or verifies it.
publish_tree :: proc(parent: string, files: []File, allocator: mem.Allocator) -> (dir: string, bad: string, err: Error) {
	name := tree_name(files)
	final, join_err := join(parent, string(name[:]), allocator)
	if join_err != .None {return "", "", join_err}
	kind, _, kind_err := entry_kind(final, allocator)
	if kind_err != .None {return final, "", kind_err}
	if kind != .Absent {
		bad, err = verify_tree(final, files, allocator)
		return final, bad, err
	}
	if make_err := os.make_directory_all(parent); make_err != nil && !os.is_directory(parent) {
		return final, "", .Write_Failed
	}
	temp, temp_err := make_temp_directory(parent, allocator)
	if temp_err != .None {return final, "", temp_err}
	for f in files {
		path, path_err := join(temp, f.path, allocator)
		if path_err != .None {
			os.remove_all(temp)
			return final, "", path_err
		}
		if slash := strings.last_index_byte(path, '/'); slash > 0 {
			if make_err := os.make_directory_all(path[:slash]); make_err != nil && !os.is_directory(path[:slash]) {
				os.remove_all(temp)
				return final, "", .Write_Failed
			}
		}
		if code, _ := write_new(path, f.data); code != .None {
			os.remove_all(temp)
			return final, "", code
		}
	}
	if rename_err := os.rename(temp, final); rename_err != nil {
		// Another process was faster: verify its result.
		os.remove_all(temp)
		if other, _, e := entry_kind(final, allocator); e != .None || other == .Absent {
			return final, "", .Write_Failed
		}
		bad, err = verify_tree(final, files, allocator)
		return final, bad, err
	}
	return final, "", .None
}
