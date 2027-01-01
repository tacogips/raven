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
VERIFY_TRACES_MAX :: 128 * 1024 * 1024

// lifetime: state and its choices belong to the command arena.
part_product_name :: proc(state: ^Verify_Reuse, index: int) -> string {
	plan := state.plan
	kind := plan.parts[index].kind
	if kind != .Build && kind != .Model {return ""}
	for replay, i in plan.parts {
		if replay.kind != .Replay {continue}
		for need in replay.after {
			if need == index && (!state.choices[index].is_local || !state.choices[i].before.known ||
			   (state.choices[index].reusable && !state.choices[i].reusable)) {
				return verify_product_name(kind)
			}
		}
	}
	return ""
}

// lifetime: the command arena owns state and its store paths.
product_store :: proc(state: ^Verify_Reuse, index: int) -> reuse.Program_Store {
	store := part_store(state, index)
	return {dir = store.dir, limit = VERIFY_PRODUCT_LIMIT, origin = store.origin}
}

@(private = "file")
verify_product_name :: proc(kind: formal.Part_Kind) -> string {
	return "runner" if kind == .Build else "traces"
}

// lifetime: state belongs to the command arena.
product_held :: proc(state: ^Verify_Reuse, index: int) -> bool {
	choice := state.choices[index]
	if !choice.reusable || part_store(state, index).dir == "" {return false}
	return reuse.program_present(product_store(state, index), state.fresh, choice.before,
	                             verify_product_name(state.plan.parts[index].kind), context.allocator,
	                             max_size = VERIFY_PRODUCT_MAX)
}

@(private = "file")
product_file_size :: proc(path: string, limit: int) -> (int, reuse.Pack_Result) {
	info, err := os.lstat(path, context.allocator)
	if err != nil {return 0, .Failed}
	defer os.file_info_delete(info, context.allocator)
	if info.type != .Regular || info.size < 0 {return 0, .Failed}
	if info.size > i64(limit) {return 0, .Too_Large}
	return int(info.size), .Done
}

@(private = "file")
write_trace_bundle :: proc(state: ^Verify_Reuse, index: int, dir, destination: string) -> (reuse.Pack_Result, int) {
	files, err := make([dynamic]reuse.Bundle_File)
	if err != nil {return .Failed, 0}
	total := 0
	for area in ([2]string{"random", "runs"}) {
		root := join_path(dir, area)
		infos, read_err := os.read_directory_by_path(root, -1, context.allocator)
		if read_err == .Not_Exist {continue}
		if read_err != nil {return .Failed, 0}
		defer os.file_info_slice_delete(infos, context.allocator)
		for info in infos {
			if !strings.has_suffix(info.name, ".itf.json") {continue}
			name := join_path(area, info.name)
			path := join_path(dir, name)
			size, bounded := product_file_size(path, VERIFY_TRACES_MAX-total)
			if bounded != .Done {return bounded, VERIFY_TRACES_MAX}
			data, data_err := os.read_entire_file(path, context.allocator)
			if data_err != nil || len(data) != size {return .Failed, 0}
			total += size
			if _, push_err := append(&files, {name, data}); push_err != nil {return .Failed, 0}
		}
	}
	if len(files) == 0 {return .Failed, 0}
	slice.sort_by(files[:], proc(a, b: reuse.Bundle_File) -> bool {return a.name < b.name})
	too_large := false
	bundle, bundle_err := reuse.bundle_encode(files[:], context.allocator, VERIFY_TRACES_MAX, &too_large)
	if too_large {return .Too_Large, VERIFY_TRACES_MAX}
	if bundle_err != nil {return .Failed, 0}
	if !product_portable(state, index, bundle) {return .Failed, 0}
	packed, result := reuse.bundle_pack(bundle, VERIFY_PRODUCT_MAX, context.allocator)
	if result != .Done {return result, VERIFY_PRODUCT_MAX}
	return .Done if os.write_entire_file(destination, packed[:]) == nil else .Failed, 0
}

// lifetime: state belongs to the command arena. The part directory belongs to the run.
product_publish :: proc(state: ^Verify_Reuse, index: int, dir: string, record: rule.Record) -> bool {
	name := part_product_name(state, index)
	if name == "" || part_store(state, index).dir == "" {return false}
	store := product_store(state, index)
	work, err := reuse.work_begin(store, name, context.allocator)
	if err != .None {return false}
	defer reuse.work_discard(&work)
	result: reuse.Pack_Result
	limit := VERIFY_PRODUCT_MAX
	kind := "program" if name == "runner" else "traces"
	if name == "runner" {
		path := join_path(dir, name)
		size: int
		size, result = product_file_size(path, limit)
		if result == .Done && (size == 0 || os.copy_file(work.program, path) != nil) {return false}
	} else {
		result, limit = write_trace_bundle(state, index, dir, work.program)
	}
	if result == .Too_Large {
		verb := "is" if name == "runner" else "are"
		fmt.printfln("note: the %s of %s %s above the limit of %d MiB; it runs again when a replay needs it",
		             kind, part_label(state.plan, index), verb, limit / (1024*1024))
	}
	if result != .Done {return false}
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
restore_traces :: proc(state: ^Verify_Reuse, index: int, dirs: []string, packed: []byte) -> bool {
	data, unpacked := reuse.bundle_unpack(packed, VERIFY_TRACES_MAX, context.allocator)
	if !unpacked {return false}
	files, ok := reuse.bundle_decode(data[:], context.allocator)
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
	bytes, ok := reuse.program_read(product_store(state, index), state.fresh, state.choices[index].before,
	                                name, context.allocator, max_size = VERIFY_PRODUCT_MAX)
	if !ok || !mkdir_p(dirs[index]) {return false}
	if name == "runner" {
		path := join_path(dirs[index], name)
		return os.write_entire_file(path, bytes) == nil &&
		       os.chmod(path, {.Read_User, .Write_User, .Execute_User}) == nil
	}
	return restore_traces(state, index, dirs, bytes)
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
