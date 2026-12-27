// Package support holds the files raven needs beside itself and publishes them: the importable
// quint-odin directory of a project and the tool tree (a cache below .raven).
//
// lifetime: every slice and string returned lives in the allocator of the call. The data slices
// of a File point into the binary (static) and stay valid for the whole process.
package support

import "core:crypto/sha2"
import "core:mem"
import "core:slice"
import "core:strings"

File :: struct {
	path: string,
	data: []byte,
} // slash separated, sorted by path

IMPORT_DIR :: "quint-odin"

Hash :: [32]byte // SHA-256

hash_bytes :: proc(data: []byte) -> (h: Hash) {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	sha2.final(&ctx, h[:])
	return
}

// SHA-256 over path, NUL, decimal length, NUL, data of each file in order.
tree_hash :: proc(files: []File) -> (h: Hash) {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	nul := [1]byte{0}
	for f in files {
		digits: [20]byte
		i := len(digits)
		n := len(f.data)
		for {
			i -= 1
			digits[i] = '0' + byte(n % 10)
			n /= 10
			if n == 0 {break}
		}
		sha2.update(&ctx, transmute([]byte)f.path)
		sha2.update(&ctx, nul[:])
		sha2.update(&ctx, digits[i:])
		sha2.update(&ctx, nul[:])
		sha2.update(&ctx, f.data)
	}
	sha2.final(&ctx, h[:])
	return
}

@(private)
is_source :: proc(name: string) -> bool {
	return strings.has_suffix(name, ".odin") && !strings.has_suffix(name, "_test.odin")
}

@(private)
add_file :: proc(list: ^[dynamic]File, prefix, name: string, data: []byte, allocator: mem.Allocator) -> bool {
	path, err := strings.concatenate({prefix, name}, allocator)
	if err != nil {return false}
	_, append_err := append(list, File{path, data})
	return append_err == nil
}

@(private)
sorted_files :: proc(list: []File) {
	slice.sort_by(list, proc(a, b: File) -> bool {return a.path < b.path})
}

// Files of quint-odin/ in a project: *.odin without *_test.odin, and .gitignore ("*\n").
import_files :: proc(allocator: mem.Allocator) -> (files: []File, err: Error) {
	list, make_err := make([dynamic]File, allocator)
	if make_err != nil {return nil, .Out_Of_Memory}
	for f in #load_directory("../quint-odin") {
		if !is_source(f.name) {continue}
		if !add_file(&list, "", f.name, f.data, allocator) {return nil, .Out_Of_Memory}
	}
	if !add_file(&list, "", ".gitignore", transmute([]byte)string("*\n"), allocator) {return nil, .Out_Of_Memory}
	sorted_files(list[:])
	return list[:], .None // safety: released only with the whole allocator (package doc), never by delete
}

// Files of the tool tree, laid out like a Raven checkout.
tool_files :: proc(allocator: mem.Allocator) -> (files: []File, err: Error) {
	list, make_err := make([dynamic]File, allocator)
	if make_err != nil {return nil, .Out_Of_Memory}
	for f in #load_directory("../ir") {
		if is_source(f.name) && !add_file(&list, "ir/", f.name, f.data, allocator) {return nil, .Out_Of_Memory}
	}
	for f in #load_directory("../ir/args") {
		if is_source(f.name) && !add_file(&list, "ir/args/", f.name, f.data, allocator) {return nil, .Out_Of_Memory}
	}
	for f in #load_directory("../ir/cmd") {
		if is_source(f.name) && !add_file(&list, "ir/cmd/", f.name, f.data, allocator) {return nil, .Out_Of_Memory}
	}
	for f in #load_directory("../ir/kernel") {
		if is_source(f.name) && !add_file(&list, "ir/kernel/", f.name, f.data, allocator) {return nil, .Out_Of_Memory}
	}
	singles := [?]File {
		{"quint-odin/codegen.py", #load("../quint-odin/codegen.py")},
		{"quint-odin/shrink.py", #load("../quint-odin/shrink.py")},
		{"lean-odin/Audit.lean", #load("../lean-odin/Audit.lean")},
		{"lean-odin/audit_axioms.py", #load("../lean-odin/audit_axioms.py")},
		{"lean-odin/bindings.py", #load("../lean-odin/bindings.py")},
		{"lean-odin/runtime.c", #load("../lean-odin/runtime.c")},
		{"tests/parity_native/spec/spec.odin", #load("../tests/parity_native/spec/spec.odin")},
	}
	for f in singles {
		if !add_file(&list, "", f.path, f.data, allocator) {return nil, .Out_Of_Memory}
	}
	sorted_files(list[:])
	return list[:], .None // safety: released only with the whole allocator (package doc), never by delete
}
