package support

import "core:mem"
import "core:strings"

BUILD_SCRIPT :: "build_raven.py"
BUILD_SCRIPT_HEADER :: "# Written by raven init; raven init updates it. sha256 "
BUILD_SCRIPT_BODY :: #load("build_raven.py")

// lifetime: the caller's allocator owns the returned text.
build_script_text :: proc(allocator: mem.Allocator) -> ([]byte, Error) {
	sum: [64]byte
	hash := hash_bytes(BUILD_SCRIPT_BODY)
	hex_into(sum[:], hash[:])
	text, err := strings.concatenate({BUILD_SCRIPT_HEADER, string(sum[:]), "\n", string(BUILD_SCRIPT_BODY)}, allocator)
	if err != nil {return nil, .Out_Of_Memory}
	return transmute([]byte)text, .None
}

// lifetime: step borrows the caller's allocator.
plan_build_script :: proc(dir: string, create: bool, allocator: mem.Allocator) -> (Step, Verdict, Error) {
	kind, is_dir, kind_err := entry_kind(dir, allocator)
	if kind_err != .None {return {}, .Refuse, kind_err}
	if kind == .Absent && !create {return {}, .Keep, .None}
	if kind != .Absent && !is_dir {
		return {}, .Refuse if create else .Keep, .None
	}
	path, join_err := join(dir, BUILD_SCRIPT, allocator)
	if join_err != .None {return {}, .Refuse, join_err}
	seen, data, too_big, err := read_regular(path, MANIFEST_LIMIT, allocator)
	if err != .None {return {}, .Refuse, err}
	if seen.kind == .Absent && !create {return {}, .Keep, .None}
	if seen.kind == .Other || too_big {return {}, .Refuse, .None}
	if seen.kind == .Regular {
		line, newline, body := strings.partition(string(data), "\n")
		sum: [64]byte
		hash := hash_bytes(transmute([]byte)body)
		hex_into(sum[:], hash[:])
		if newline == "" || !strings.has_prefix(line, BUILD_SCRIPT_HEADER) ||
		   strings.trim_prefix(line, BUILD_SCRIPT_HEADER) != string(sum[:]) {
			return {}, .Refuse, .None
		}
	}
	text, text_err := build_script_text(allocator)
	if text_err != .None {return {}, .Refuse, text_err}
	if seen.kind == .Regular && seen.hash == hash_bytes(text) {return {}, .Keep, .None}
	update := seen.kind == .Regular
	return {kind = .Write, name = BUILD_SCRIPT, data = text, expected = seen, update = update},
	       .Update if update else .Create, .None
}
