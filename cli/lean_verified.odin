package main

import "core:fmt"
import "core:os"
import "core:strings"
import "../formal"
import "../reuse"
import rule "../reuse/rule"

LEAN_VERIFIED_ENV :: "RAVEN_LEAN_VERIFIED"
LEAN_VERIFIED_HEADER :: "raven-lean-modules 1\n"
LEAN_TOOLCHAIN_ROOTS :: [4]string{"Init", "Std", "Lean", "Lake"}

// lifetime: paths borrow the manifest text, which the command arena owns.
Lean_Row :: struct {source, olean: rule.Digest, rel, path: string}
Lean_Verified :: struct {root: string, keep: bool, rows: map[string]Lean_Row}

verified_sum_body :: proc(text: string) -> (string, bool) {
	if len(text) < 69 || text[len(text)-1] != '\n' {return "", false}
	body, sum := text[:len(text)-69], text[len(text)-69:len(text)-1]
	if !strings.has_suffix(body, "\n") || !strings.has_prefix(sum, "sum ") {return "", false}
	key, ok := reuse.parse_digest(sum[4:])
	return body, ok && rule.same_digest(key, reuse.content_digest(body))
}

verified_sum_line :: proc(body: string) -> string {
	sum := reuse.hex_digest(reuse.content_digest(body))
	return fmt.aprintf("sum %s\n", string(sum[:]))
}

verified_printable :: proc(text: string) -> bool {
	for c in transmute([]byte)text {
		if c < 32 || c == 127 {return false}
	}
	return true
}

lean_toolchain_module :: proc(rel: string) -> bool {
	first, _, _ := strings.partition(rel, "/")
	for name in LEAN_TOOLCHAIN_ROOTS {
		if strings.trim_suffix(first, ".lean") == name {return true}
	}
	return false
}

// A standard module resolved from this private output is a project shadow.
// A consumer that no longer sees its source would otherwise resolve it from the toolchain.
lean_has_toolchain_shadow :: proc(directory: string) -> bool {
	for name in LEAN_TOOLCHAIN_ROOTS {
		path := join_path(directory, name)
		if path_lexists(path) || path_lexists(strings.concatenate({path, ".olean"})) {return true}
	}
	return false
}

lean_shareable_rel :: proc(rel: string) -> bool {
	return strings.has_suffix(rel, ".lean") && valid_module_path(strings.trim_suffix(rel, ".lean")) &&
	       !lean_toolchain_module(rel)
}

lean_verified_parse :: proc(text: string) -> (Lean_Verified, bool) {
	body, valid := verified_sum_body(text)
	if !valid || !strings.has_prefix(body, LEAN_VERIFIED_HEADER) {return {}, false}
	rest := strings.trim_prefix(body, LEAN_VERIFIED_HEADER)
	root, _, remaining := strings.partition(rest, "\n")
	if !strings.has_prefix(root, "root ") || len(root) == 5 || !verified_printable(root) {return {}, false}
	manifest := Lean_Verified{root = root[5:]}
	if strings.has_prefix(remaining, "keep\n") {
		manifest.keep = true
		remaining = strings.trim_prefix(remaining, "keep\n")
	}
	rows, rows_err := make(map[string]Lean_Row, 16, context.allocator)
	if rows_err != nil {return {}, false}
	folded, folded_err := make(map[string]bool, 16, context.allocator)
	if folded_err != nil {return {}, false}
	for remaining != "" {
		line, _, tail := strings.partition(remaining, "\n")
		remaining = tail
		if !strings.has_prefix(line, "module ") || len(line) <= 137 || line[71] != ' ' || line[136] != ' ' {return {}, false}
		source, source_ok := reuse.parse_digest(line[7:71])
		olean, olean_ok := reuse.parse_digest(line[72:136])
		rel, _, path := strings.partition(line[137:], "\t")
		if !source_ok || !olean_ok || !lean_shareable_rel(rel) || !path_is_absolute(path) || !verified_printable(path) {
			return {}, false
		}
		lower, lower_err := strings.to_lower(rel)
		if lower_err != nil || lower in folded {return {}, false}
		if _, err := map_insert(&folded, lower, true); err != nil {return {}, false}
		if _, err := map_insert(&rows, rel, Lean_Row{source, olean, rel, path}); err != nil {return {}, false}
	}
	manifest.rows = rows
	return manifest, true
}

lean_verified_read :: proc() -> Lean_Verified {
	path := os.get_env_alloc(LEAN_VERIFIED_ENV, context.allocator)
	os.unset_env(LEAN_VERIFIED_ENV)
	if path == "" || os.get_env_alloc("LEAN_PATH", context.allocator) != "" {return {}}
	data, ok := lean_read_regular(path, 1024 * 1024)
	if !ok {return {}}
	manifest, valid := lean_verified_parse(string(data))
	return manifest if valid else {}
}

// lifetime: the byte slice belongs to the current arena.
lean_read_regular :: proc(path: string, limit: int) -> ([]byte, bool) {
	info, stat_err := os.lstat(path, context.allocator)
	if stat_err != nil {return nil, false}
	defer os.file_info_delete(info, context.allocator)
	if info.type != .Regular || info.size < 0 || info.size > i64(limit) {return nil, false}
	bytes, err := os.read_entire_file(path, context.allocator)
	return bytes, err == nil && len(bytes) == int(info.size)
}

lean_has_split :: proc(olean: string) -> bool {
	stem := strings.trim_suffix(olean, ".olean")
	for suffix in LEAN_SPLIT_SUFFIXES {
		if path_lexists(strings.concatenate({stem, suffix})) {return true}
	}
	return false
}

// lifetime: ctx belongs to the command and owns the decision map.
lean_take_verified :: proc(ctx: ^Lean_Ctx, rel: string) -> bool {
	if ctx.verified.root != ctx.src_root {return false}
	if taken, decided := ctx.taken[rel]; decided {return taken}
	row, exists := ctx.verified.rows[rel]
	if !exists || !lean_file_below_root(ctx.src_root, rel) {return false}
	// A provisional refusal also terminates recursion on an import cycle.
	if _, err := map_insert(&ctx.taken, rel, false); err != nil {return false}
	source, source_ok := lean_read_regular(join_path(ctx.src_root, rel), VERIFY_PRODUCT_MAX)
	if !source_ok || !rule.same_digest(row.source, reuse.content_digest(string(source))) {return false}
	// Use the same scanner as the key capture. In particular a project
	// dependency that disappeared since capture still has to validate.
	imports, certain, import_err := formal.lean_source_imports(string(source), context.allocator)
	if import_err != nil || !certain {return false}
	for module in imports {
		slashed, _ := strings.replace_all(module, ".", "/")
		child := strings.concatenate({slashed, ".lean"})
		if lean_toolchain_module(child) && !path_lexists(join_path(ctx.src_root, child)) {continue}
		if !lean_take_verified(ctx, child) {return false}
	}
	olean := join_path(ctx.olean_dir, strings.concatenate({strings.trim_suffix(rel, ".lean"), ".olean"}))
	if path_lexists(olean) {return false}
	data, read_ok := lean_read_regular(row.path, VERIFY_PRODUCT_MAX)
	if !read_ok || !rule.same_digest(row.olean, reuse.content_digest(string(data))) {return false}
	if !mkdir_p(dirname(olean)) || publish_files({{olean, string(data)}}).kind != "" {return false}
	ctx.taken[rel] = true
	fmt.printfln("verified import: %s (compiled and audited by its own part)", rel)
	return true
}

// Compare the physical and logical paths so a symlink cannot change the Lean module name.
lean_file_below_root :: proc(root, rel: string) -> bool {
	physical_root, root_ok := lean_real_path(root)
	file, file_ok := lean_real_path(join_path(root, rel))
	return root_ok && file_ok && file == join_path(physical_root, rel)
}

lean_keep :: proc(ctx: ^Lean_Ctx, output, root, file, olean: string) {
	if !ctx.verified.keep || ctx.verified.root != ctx.src_root || lean_has_split(olean) {return}
	for imported in ctx.built {
		if lean_toolchain_module(imported) {return}
	}
	rel := strings.trim_prefix(file, join_path(root, ""))
	if !lean_shareable_rel(rel) {return}
	dst := join_path(output, strings.concatenate({strings.trim_suffix(rel, ".lean"), ".olean"}))
	if lean_output_safe(output, strings.trim_prefix(dst, join_path(output, ""))) && mkdir_p(dirname(dst)) {
		lean_copy(olean, dst)
	}
}
