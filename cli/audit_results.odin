package main

import "core:fmt"
import "core:os"
import "core:strings"
import "../reuse"
import rule "../reuse/rule"

// lifetime: these paths are borrowed from the Lean command arena.
Audit_Inputs :: struct {
	directory, modules: string,
}

audit_results_dir: string
audit_external_path: bool

audit_read_environment :: proc() {
	root := os.get_env_alloc("RAVEN_AUDIT_RESULTS", context.allocator)
	os.unset_env("RAVEN_AUDIT_RESULTS")
	audit_results_dir = ""
	if is_absolute(root) {
		if info, err := os.lstat(root, context.allocator); err == nil && info.type == .Directory {
			audit_results_dir = root
		}
	}
	audit_external_path = os.get_env_alloc("LEAN_PATH", context.allocator) != ""
}

audit_result_key :: proc(at: Audit_Inputs, olean: string) -> (rule.Digest, bool) {
	if audit_results_dir == "" || audit_external_path {return {}, false}
	for dir in ([]string{at.directory, at.modules}) {
		if dir == "" {continue}
		for name in ([]string{"Init", "Std", "Lean", "Lake"}) {
			if path_lexists(join_path(dir, name)) ||
				path_lexists(join_path(dir, strings.concatenate({name, ".olean"}))) {return {}, false}
		}
	}
	return audit_artifact_digest(olean)
}

audit_artifact_digest :: proc(path: string) -> (rule.Digest, bool) {
	info, err := os.lstat(path, context.allocator)
	if err != nil {return {}, false}
	defer os.file_info_delete(info, context.allocator)
	if info.type != .Regular {return {}, false}
	bytes, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {return {}, false}
	defer delete(bytes)
	return reuse.content_digest(string(bytes)), true
}

audit_result_lock :: proc(store: string, own: rule.Digest) -> (reuse.File_Lock, bool) {
	lock_dir := join_path(store, "locks")
	if !mkdir_p(lock_dir) {return 0, false}
	wire := reuse.hex_digest(own)
	lock, status := reuse.file_lock(join_path(lock_dir, string(wire[:3])), false, true, false, context.allocator)
	return lock, status == .Locked
}

audit_result_lookup :: proc(store: string, own: rule.Digest, at: Audit_Inputs) -> (string, bool) {
	wire := reuse.hex_digest(own)
	text, err := read_text_file(join_path(store, string(wire[:])))
	if err.kind != "" {return "", false}
	header, rest, ok := audit_cut(text, "\n")
	if !ok || !strings.has_prefix(header, "sum ") {return "", false}
	sum, valid := reuse.parse_digest(header[4:])
	if !valid || !rule.same_digest(sum, reuse.content_digest(rest)) {return "", false}
	rows, result, separated := audit_cut(rest, "\n\n")
	if !separated {return "", false}
	entry := false
	for row in strings.split_iterator(&rows, "\n") {
		kind, fields, has_kind := audit_cut(row, " ")
		path, hex, has_path := audit_cut(fields, " ")
		if !has_kind || !has_path || !audit_relative_artifact(path) {return "", false}
		wanted, valid_hex := reuse.parse_digest(hex)
		if !valid_hex {return "", false}
		root := at.directory
		switch kind {
		case "own":
			if path == AUDIT_MODULE + ".olean" {
				entry = rule.same_digest(own, wanted)
			}
		case "dep":
			root = at.modules
			if root == "" || path_lexists(join_path(at.directory, path)) {return "", false}
		case:
			return "", false
		}
		have, exists := audit_input_digest(join_path(root, path), path)
		if !exists || !rule.same_digest(have, wanted) {return "", false}
	}
	return result, entry
}

audit_result_store :: proc(store: string, own: rule.Digest, at: Audit_Inputs, inputs, text: string) -> bool {
	rows, alloc_err := make([dynamic]string, 0, 8)
	if alloc_err != nil {return false}
	defer delete(rows)
	files := inputs
	entry := false
	for line in strings.split_lines_iterator(&files) {
		if line == "" {continue}
		_, path, separated := audit_cut(line, "\t")
		if !separated {return false}
		kind := "own"
		relative := ""
		if lean_inside(path, at.directory) {
			relative = path[len(join_path(at.directory, "")):]
		} else if at.modules != "" && lean_inside(path, at.modules) {
			kind = "dep"
			relative = path[len(join_path(at.modules, "")):]
		} else {
			return false
		}
		if !audit_relative_artifact(relative) {return false}
		key, valid := audit_input_digest(path, relative)
		if !valid {return false}
		if kind == "own" && relative == AUDIT_MODULE + ".olean" {
			entry = rule.same_digest(own, key)
		}
		wire := reuse.hex_digest(key)
		if _, err := append(&rows, fmt.aprintf("%s %s %s\n", kind, relative, string(wire[:]))); err != nil {return false}
	}
	if !entry {return false}
	if _, err := append(&rows, "\n", text); err != nil {return false}
	body := strings.concatenate(rows[:])
	sum := reuse.hex_digest(reuse.content_digest(body))
	wire := reuse.hex_digest(own)
	result := strings.concatenate({"sum ", string(sum[:]), "\n", body})
	return publish_files({{join_path(store, string(wire[:])), result}}).kind == ""
}

// A newly added signature would cause Lean to load additional input files. Include
// its presence in the main artifact's witness, besides hashing the signature row.
@(private = "file")
audit_input_digest :: proc(path, relative: string) -> (rule.Digest, bool) {
	key, ok := audit_artifact_digest(path)
	if !ok {return {}, false}
	if strings.has_suffix(relative, ".olean") && path_lexists(strings.concatenate({strings.trim_suffix(path, ".olean"), ".ir.sig"})) {
		wire := reuse.hex_digest(key)
		return reuse.content_digest(strings.concatenate({"ir.sig\n", string(wire[:])})), true
	}
	return key, true
}

@(private = "file")
audit_relative_artifact :: proc(path: string) -> bool {
	if path == "" || is_absolute(path) || strings.contains_any(path, " \t\r\n\\\x00") {return false}
	rest := path
	for piece in strings.split_iterator(&rest, "/") {
		if piece == "" || piece == "." || piece == ".." {return false}
	}
	return true
}

audit_cut :: proc(s, sep: string) -> (before, after: string, found: bool) {
	at := strings.index(s, sep)
	if at < 0 {return s, "", false}
	return s[:at], s[at+len(sep):], true
}
