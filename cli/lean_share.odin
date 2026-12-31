package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "../formal"
import "../reuse"
import rule "../reuse/rule"

Lean_Module_State :: enum {Unknown, Ready, Unavailable}
Lean_Module :: struct {
	state: Lean_Module_State,
	source, olean: rule.Digest,
	path: string, // lifetime: the command arena owns this absolute path
}
Lean_Share :: struct {
	modules: []Lean_Module,
	wanted: []bool,
}

lean_share_make :: proc(state: ^Verify_Reuse) -> Lean_Share {
	if state.lean_path != "" {return {}}
	modules, err := make([]Lean_Module, len(state.plan.parts), state.allocator)
	if err != nil {return {}}
	wanted, wanted_err := make([]bool, len(modules), state.allocator)
	if wanted_err != nil {return {}}
	for part in state.plan.parts {
		for dep in part.imported {wanted[dep] = true}
	}
	return {modules, wanted}
}

lean_shared_path :: proc(part: formal.Part, dir: string) -> (rel, path: string) {
	rel = formal.lean_module_relative(part.root, part.path)
	if !lean_shareable_rel(rel) {return "", ""}
	return rel, join_path(dir, strings.concatenate({"olean/", strings.trim_suffix(rel, ".lean"), ".olean"}))
}

lean_share_ready :: proc(state: ^Verify_Reuse, index: int, source: rule.Digest, data: []byte, path: string) -> bool {
	kept, err := strings.clone(path, state.allocator)
	if err != nil {return false}
	state.lean.modules[index] = Lean_Module{.Ready, source, reuse.content_digest(string(data)), kept}
	return true
}

lean_share_passed :: proc(state: ^Verify_Reuse, cache: ^reuse.Cache, index: int, dir: string, record: rule.Record) -> bool {
	if len(state.lean.wanted) == 0 || !state.lean.wanted[index] {return false}
	state.lean.modules[index].state = .Unavailable
	part := state.plan.parts[index]
	rel, path := lean_shared_path(part, dir)
	if path == "" || !lean_file_below_root(part.root, rel) || lean_has_split(path) ||
	   (part.kind == .Definitions && lean_has_toolchain_shadow(join_path(dir, "olean"))) {return false}
	source, found := reuse.captured_digest(cache, part.path)
	if !found {return false}
	data, read_ok := lean_read_regular(path, VERIFY_PRODUCT_MAX)
	if !read_ok || !lean_share_ready(state, index, source, data, path) {return false}

	store := reuse.Program_Store{state.store.dir, VERIFY_PRODUCT_LIMIT}
	work, err := reuse.work_begin(store, "olean", context.allocator)
	if err != .None {return false}
	defer reuse.work_discard(&work)
	if os.write_entire_file(work.program, data) != nil {return false}
	program, pub_err := reuse.program_publish(store, &work, record, "olean", part_label(state.plan, index),
	                                         context.allocator, prune_records = false)
	if pub_err != .None {return false}
	reuse.program_close(&program)
	return true
}

lean_share_restore :: proc(state: ^Verify_Reuse, dirs: []string, index: int) {
	state.lean.modules[index].state = .Unavailable
	part := state.plan.parts[index]
	rel, path := lean_shared_path(part, dirs[index])
	if path == "" || !lean_file_below_root(part.root, rel) {return}
	source, found := reuse.captured_digest(&state.cache, part.path)
	if !found {return}
	store := reuse.Program_Store{state.store.dir, VERIFY_PRODUCT_LIMIT}
	program, opened := reuse.program_open(store, state.fresh, state.choices[index].before, "olean", context.allocator,
	                                     max_size = VERIFY_PRODUCT_MAX)
	if !opened {return}
	defer reuse.program_close(&program)
	data, read_ok := lean_read_regular(program.path, VERIFY_PRODUCT_MAX)
	if !read_ok || u64(len(data)) != program.product.size {return}
	tagged, alloc_err := strings.concatenate({"olean\x00", string(data)})
	if alloc_err != nil || !rule.same_digest(program.product.digest, reuse.content_digest(tagged)) {return}
	if !mkdir_p(dirname(path)) || publish_files({{path, string(data)}}).kind != "" {return}
	lean_share_ready(state, index, source, data, path)
}

lean_share_visit :: proc(plan: formal.Plan, seen: []bool, index: int) {
	if seen[index] {return}
	seen[index] = true
	for imported in plan.parts[index].imported {lean_share_visit(plan, seen, imported)}
}

lean_share_for :: proc(state: ^Verify_Reuse, dirs: []string, index: int) -> string {
	if len(state.lean.wanted) == 0 {return ""}
	part := state.plan.parts[index]
	keep := part.kind == .Proof && state.lean.wanted[index]
	if !keep && len(part.imported) == 0 {return ""}
	if part.root == "" || !verified_printable(part.root) {return ""}
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {return ""}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	seen, err := make([]bool, len(dirs), context.allocator)
	if err != nil {return ""}
	for imported in part.imported {lean_share_visit(state.plan, seen, imported)}
	lines, lines_err := make([dynamic]string, 0, len(dirs) + 3, context.allocator)
	if lines_err != nil {return ""}
	if _, push_err := append(&lines, LEAN_VERIFIED_HEADER, fmt.aprintf("root %s\n", part.root)); push_err != nil {return ""}
	if keep {
		if _, push_err := append(&lines, "keep\n"); push_err != nil {return ""}
	}
	for needed, dep in seen {
		if !needed {continue}
		if state.lean.modules[dep].state == .Unknown && !state.run_parts[dep] {
			lean_share_restore(state, dirs, dep)
		}
		module := state.lean.modules[dep]
		if module.state != .Ready || !verified_printable(module.path) {continue}
		rel := formal.lean_module_relative(part.root, state.plan.parts[dep].path)
		src, obj := reuse.hex_digest(module.source), reuse.hex_digest(module.olean)
		line := fmt.aprintf("module %s %s %s\t%s\n", string(src[:]), string(obj[:]), rel, module.path)
		if _, push_err := append(&lines, line); push_err != nil {return ""}
	}
	if !keep && len(lines) == 2 {return ""}
	body, body_err := strings.concatenate(lines[:])
	if body_err != nil {return ""}
	wire, wire_err := strings.concatenate({body, verified_sum_line(body)})
	if wire_err != nil {return ""}
	path, path_err := strings.concatenate({dirs[index], "/imports.txt"}, state.allocator)
	if path_err != nil || publish_files({{path, wire}}).kind != "" {return ""}
	return path
}
