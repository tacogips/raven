package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "../formal"
import "../reuse"
import rule "../reuse/rule"

VERIFY_PRODUCT_LIMIT :: 512 * 1024 * 1024
VERIFY_PRODUCT_MAX :: 64 * 1024 * 1024

part_product_name :: proc(plan: formal.Plan, index: int) -> string {
	kind := plan.parts[index].kind
	if kind != .Build && kind != .Model {return ""}
	for replay in plan.parts {
		if replay.kind != .Replay {continue}
		for need in replay.after {
			if need == index {return "runner" if kind == .Build else "traces"}
		}
	}
	return ""
}

@(private = "file")
// lifetime: the command arena owns state and its store path.
product_store :: proc(state: ^Verify_Reuse) -> reuse.Program_Store {
	return {state.store.dir, VERIFY_PRODUCT_LIMIT}
}

@(private = "file")
verify_product_name :: proc(kind: formal.Part_Kind) -> string {
	return "runner" if kind == .Build else "traces"
}

// lifetime: state belongs to the command arena.
product_held :: proc(state: ^Verify_Reuse, index: int) -> bool {
	choice := state.choices[index]
	if !choice.reusable || state.store.dir == "" {return false}
	program, ok := reuse.program_open(product_store(state), state.fresh, choice.before,
	                                  verify_product_name(state.plan.parts[index].kind), context.allocator,
	                                  max_size = VERIFY_PRODUCT_MAX, touch = false)
	if ok {reuse.program_close(&program)}
	return ok
}

@(private = "file")
product_file_size :: proc(path: string, limit: int) -> (int, bool) {
	info, err := os.lstat(path, context.allocator)
	if err != nil {return 0, false}
	defer os.file_info_delete(info, context.allocator)
	if info.type != .Regular || info.size < 0 || info.size > i64(limit) {return 0, false}
	return int(info.size), true
}

@(private = "file")
write_trace_bundle :: proc(dir, destination: string) -> bool {
	files, err := make([dynamic]reuse.Bundle_File)
	if err != nil {return false}
	total := 0
	for area in ([2]string{"random", "runs"}) {
		root := join_path(dir, area)
		infos, read_err := os.read_directory_by_path(root, -1, context.allocator)
		if read_err == .Not_Exist {continue}
		if read_err != nil {return false}
		defer os.file_info_slice_delete(infos, context.allocator)
		for info in infos {
			if !strings.has_suffix(info.name, ".itf.json") {continue}
			name := join_path(area, info.name)
			path := join_path(dir, name)
			size, bounded := product_file_size(path, VERIFY_PRODUCT_MAX-total)
			if !bounded {return false}
			data, data_err := os.read_entire_file(path, context.allocator)
			if data_err != nil || len(data) != size {return false}
			total += size
			if _, push_err := append(&files, {name, data}); push_err != nil {return false}
		}
	}
	if len(files) == 0 {return false}
	slice.sort_by(files[:], proc(a, b: reuse.Bundle_File) -> bool {return a.name < b.name})
	bundle, bundle_err := reuse.bundle_encode(files[:], context.allocator, VERIFY_PRODUCT_MAX)
	return bundle_err == nil && os.write_entire_file(destination, bundle) == nil
}

// lifetime: state belongs to the command arena. The part directory belongs to the run.
product_publish :: proc(state: ^Verify_Reuse, index: int, dir: string, record: rule.Record) -> bool {
	name := part_product_name(state.plan, index)
	if name == "" || state.store.dir == "" {return false}
	store := product_store(state)
	work, err := reuse.work_begin(store, name, context.allocator)
	if err != .None {return false}
	defer reuse.work_discard(&work)
	if name == "runner" {
		path := join_path(dir, name)
		size, bounded := product_file_size(path, VERIFY_PRODUCT_MAX)
		if !bounded || size == 0 || os.copy_file(work.program, path) != nil {return false}
	} else if !write_trace_bundle(dir, work.program) {return false}
	program, publish_err := reuse.program_publish(store, &work, record, name, part_label(state.plan, index),
	                                              context.allocator, prune_records = false)
	if publish_err != .None {return false}
	reuse.program_close(&program)
	return true
}

trace_count_matches :: proc(found, wanted: int) -> bool {
	return found >= 1 if wanted < 0 else found == wanted
}

@(private = "file")
restore_traces :: proc(state: ^Verify_Reuse, index: int, dirs: []string, program: reuse.Program) -> bool {
	data, err := os.read_entire_file(program.path, context.allocator)
	if err != nil || u64(len(data)) != program.product.size {return false}
	files, ok := reuse.bundle_decode(data, context.allocator)
	if !ok || len(files) == 0 {return false}
	dir := dirs[index]
	steps := part_steps(state.plan.parts[index], state.plan, dirs, index, "", state.odin_env)
	for step in steps {
		if step.count_dir != "" && !mkdir_p(step.count_dir) {return false}
	}
	for file in files {
		path := join_path(dir, file.name)
		parent, _ := os.split_path(path)
		if !os.is_directory(parent) || os.write_entire_file(path, file.data) != nil {return false}
	}
	for step in steps {
		if step.count_dir == "" {continue}
		infos, read_err := os.read_directory_by_path(step.count_dir, -1, context.allocator)
		if read_err != nil {return false}
		defer os.file_info_slice_delete(infos, context.allocator)
		if !trace_count_matches(len(infos), step.count) {return false}
	}
	return true
}

@(private = "file")
product_restore :: proc(state: ^Verify_Reuse, index: int, dirs: []string) -> bool {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {return false}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	name := verify_product_name(state.plan.parts[index].kind)
	program, ok := reuse.program_open(product_store(state), state.fresh, state.choices[index].before,
	                                  name, context.allocator, max_size = VERIFY_PRODUCT_MAX)
	if !ok {return false}
	defer reuse.program_close(&program)
	if !mkdir_p(dirs[index]) {return false}
	if name == "runner" {return copy_odin_program(program, join_path(dirs[index], name))}
	return restore_traces(state, index, dirs, program)
}

// lifetime: state belongs to the command arena.
restore_products :: proc(state: ^Verify_Reuse, dir: string) -> bool {
	dirs, err := make([]string, len(state.plan.parts))
	if err != nil {return false}
	for i in 0..<len(dirs) {dirs[i] = part_directory(dir, state.plan, i)}
	for wanted, i in state.restore {
		if !wanted || product_restore(state, i, dirs) {continue}
		if remove_err := os.remove_all(dirs[i]); remove_err != nil && remove_err != .Not_Exist {return false}
		state.run_parts[i] = true
		for need in state.plan.parts[i].after {
			if state.plan.parts[need].kind == .Tool {state.run_parts[need] = true}
		}
		kind := "program" if state.plan.parts[i].kind == .Build else "traces"
		fmt.printfln("note: the stored %s of %s cannot be read; it runs again", kind, part_label(state.plan, i))
	}
	return true
}
