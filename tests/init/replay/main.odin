#+feature dynamic-literals
// Replays traces of specs/init_publish.qnt against support.plan_directory and apply_step on
// real files. After each state the disk and the manifest are read by code of this file.
package main

import "core:crypto/sha2"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import q "../../../quint-odin"
import "../../../support"

// lifetime: files, plan and dir live in arena, which lasts from `init` to the end of the trace.
State :: struct {
	arena:   virtual.Arena,
	dir:     string,
	plan:    support.Plan,
	next:    int, // index of the next step; the plan is dropped when len(plan.steps) == next
	refused: bool,
}

release :: proc(s: ^State, v: int) -> []support.File {
	a := virtual.arena_allocator(&s.arena)
	list := make([dynamic]support.File, a)
	av := fmt.aprintf("a%d\n", v, allocator = a)
	append(&list, support.File{"a.odin", transmute([]byte)av})
	if v < 3 {
		bv := fmt.aprintf("b%d\n", v, allocator = a)
		append(&list, support.File{"b.odin", transmute([]byte)bv})
	}
	return list[:]
}

drop_plan :: proc(s: ^State) {
	s.plan = {}
	s.next = 0
}

file_path :: proc(s: ^State, name: string) -> string {
	return fmt.tprintf("%s/%s", s.dir, name)
}

int_of :: proc(row: q.Row, name: string) -> (int, bool) {
	n, ok := q.integer(row[name])
	return int(n), ok
}

init_action :: proc(s: ^State, row: q.Row) -> bool {
	if s.dir != "" {os.remove_all(s.dir)}
	drop_plan(s)
	s.refused = false
	if s.arena.curr_block != nil {virtual.arena_free_all(&s.arena)} else if virtual.arena_init_growing(&s.arena) != nil {return false}
	dir, err := os.make_directory_temp(".raven", "init-replay.", virtual.arena_allocator(&s.arena))
	s.dir = dir
	return err == nil
}

start_action :: proc(s: ^State, row: q.Row) -> bool {
	v, ok := int_of(row, "arg")
	if !ok || v < 1 || v > 3 || s.next < len(s.plan.steps) {return false}
	plan, err := support.plan_directory(s.dir, release(s, v), virtual.arena_allocator(&s.arena))
	if err != .None {
		fmt.eprintln("plan_directory", err)
		return false
	}
	s.plan, s.next = plan, 0
	s.refused = len(plan.refusals) > 0
	return true
}

step_action :: proc(s: ^State, row: q.Row) -> bool {
	if s.next >= len(s.plan.steps) {return false}
	err, os_err := support.apply_step(s.dir, s.plan.steps[s.next])
	s.next += 1
	s.refused = false
	#partial switch err {
	case .None:
	case .Changed:
		s.refused = true
		drop_plan(s)
	case:
		fmt.eprintln("apply_step", err, os_err)
		return false
	}
	return true
}

crash_action :: proc(s: ^State, row: q.Row) -> bool {
	drop_plan(s)
	s.refused = false
	return true
}

user_write :: proc(s: ^State, row: q.Row) -> (name: string, ok: bool) {
	file, got := int_of(row, "arg")
	if !got || file < 1 || file > 2 {return "", false}
	s.refused = false
	return "a.odin" if file == 1 else "b.odin", true
}

edit_action :: proc(s: ^State, row: q.Row) -> bool {
	name, ok := user_write(s, row)
	return ok && os.write_entire_file(file_path(s, name), transmute([]byte)string("user\n")) == nil
}

delete_action :: proc(s: ^State, row: q.Row) -> bool {
	name, ok := user_write(s, row)
	return ok && os.remove(file_path(s, name)) == nil
}

content_of :: proc(s: ^State, name: string, letter: string) -> int {
	data, err := os.read_entire_file(file_path(s, name), context.temp_allocator)
	if err != nil {return 0}
	text := string(data)
	if text == "user\n" {return 9}
	for v in 1 ..= 3 {
		if text == fmt.tprintf("%s%d\n", letter, v) {return v}
	}
	return -1
}

digest :: proc(text: string) -> string {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, transmute([]byte)text)
	sum: [32]byte
	sha2.final(&ctx, sum[:])
	b := strings.builder_make(context.temp_allocator)
	for c in sum {fmt.sbprintf(&b, "%02x", c)}
	return strings.to_string(b)
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	listed: [4]int
	ready := 0
	if data, err := os.read_entire_file(file_path(s, ".raven-support"), context.temp_allocator); err == nil {
		lines := strings.split_lines(string(data), context.temp_allocator)
		if len(lines) < 3 || lines[0] != "raven-support 1" {return false}
		ready = 1 if lines[1] == "state ready" else 0
		for line in lines[2:] {
			for v in 1 ..= 3 {
				if line == fmt.tprintf("%s a.odin", digest(fmt.tprintf("a%d\n", v))) {listed[v] = 1}
			}
		}
	}
	actual := [?]struct {
		name:  string,
		value: int,
	} {
		{"a", content_of(s, "a.odin", "a")},
		{"b", content_of(s, "b.odin", "b")},
		{"r1", listed[1]},
		{"r2", listed[2]},
		{"r3", listed[3]},
		{"ready", ready},
		{"refused", int(s.refused)},
	}
	for item in actual {
		want, ok := int_of(row, item.name)
		if !ok || want != item.value {
			fmt.eprintfln("%s: disk has %d", item.name, item.value)
			return false
		}
	}
	phase, ok := int_of(row, "phase")
	left := s.next < len(s.plan.steps)
	if !ok || left != (phase != 0) {
		fmt.eprintfln("a step is left: %v", left)
		return false
	}
	return true
}

main :: proc() {
	model := q.Model(State) {
		selector = "op",
		actions = {
			"init" = init_action,
			"start" = start_action,
			"step" = step_action,
			"crash" = crash_action,
			"edit" = edit_action,
			"delete" = delete_action,
		},
		matches = matches,
	}
	defer delete(model.actions)
	if len(os.args) < 2 {os.exit(2)}
	for path in os.args[1:] {
		state: State
		ok := q.replay(model, &state, path)
		if state.dir != "" {os.remove_all(state.dir)}
		virtual.arena_destroy(&state.arena)
		if !ok {os.exit(1)}
		free_all(context.temp_allocator)
	}
	fmt.println("Replayed", len(os.args) - 1, "traces")
}
