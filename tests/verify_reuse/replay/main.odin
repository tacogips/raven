#+feature dynamic-literals
package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import q "../../../quint-odin"
import "../../../reuse"
import rule "../../../reuse/rule"

Run :: struct {
	phase, before_version, read_version, changed: int,
	before: rule.Inputs,
	pending: reuse.Pending,
}

State :: struct {
	dir, input: string,
	store: reuse.Store,
	runs: [2]Run,
	slots: [2]int,
	keys: [2]rule.Digest,
}

capture :: proc(path: string) -> rule.Inputs {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {return {}}
	defer virtual.arena_destroy(&arena)
	allocator := virtual.arena_allocator(&arena)
	cache, ce := reuse.cache_make(allocator)
	if ce != nil {return {}}
	c, err := reuse.capture_make(&cache, allocator)
	if err != nil {return {}}
	reuse.add_required_file(&c, path)
	return reuse.capture_end(&c)
}

value :: proc(row: q.Row, name: string) -> int {
	n, ok := q.integer(row[name])
	return int(n) if ok else -1
}

version_of :: proc(s: ^State) -> int {
	bytes, err := os.read_entire_file(s.input, context.temp_allocator)
	if err != nil || len(bytes) != 1 {return 0}
	return int(bytes[0]-'0')
}

replace_input :: proc(s: ^State, version: int) -> bool {
	name := fmt.aprintf("%s/next", s.dir)
	return os.write_entire_file(name, fmt.aprint(version)) == nil && os.rename(name, s.input) == nil
}

init_action :: proc(s: ^State, row: q.Row) -> bool {
	if !replace_input(s, 2) {return false}
	s.keys[1] = capture(s.input).key
	if !replace_input(s, 1) {return false}
	s.keys[0] = capture(s.input).key
	return !rule.same_digest(s.keys[0], s.keys[1])
}

edit_action :: proc(s: ^State, row: q.Row) -> bool {
	if !replace_input(s, value(row, "arg")) {return false}
	for &r in s.runs {
		if r.phase == 1 || r.phase == 2 {r.changed = 1}
	}
	return true
}

begin_action :: proc(s: ^State, row: q.Row) -> bool {
	arg := value(row, "arg")
	r := &s.runs[arg%10] // lifetime: replay state owns both runs.
	r^ = Run{phase = 1, before_version = version_of(s), before = capture(s.input)}
	if !r.before.known {return false}
	record := reuse.store_lookup(s.store, r.before.key, context.allocator)
	if rule.may_reuse(arg >= 10, r.before, record) {r.phase = 5}
	return true
}

finish_action :: proc(s: ^State, row: q.Row) -> bool {
	r := &s.runs[value(row, "arg")] // lifetime: replay state owns both runs.
	r.read_version = version_of(s)
	outcome := rule.outcome_of(0 if r.read_version == 1 else 1)
	r.phase = 2 if outcome == .Passed else 6
	if r.phase == 6 {
		if rule.may_store(outcome, r.before, capture(s.input)) {return false}
		if reuse.store_drop(s.store, r.before.key) != .None {return false}
		s.slots[r.before_version-1] = 0
		return true
	}
	return true
}

write_action :: proc(s: ^State, row: q.Row) -> bool {
	at := value(row, "arg")
	r := &s.runs[at] // lifetime: replay state owns both runs.
	r.phase = 4
	after := capture(s.input)
	if !after.known {return false}
	if !rule.may_store(.Passed, r.before, after) {return true}
	pending, err := reuse.store_begin(s.store, rule.record_of(.Passed, r.before), "model pass", context.allocator)
	if err != .None {return false}
	r.pending = pending
	r.phase = 3
	other := s.runs[1-at].pending.temp
	return r.pending.temp != other
}

publish_action :: proc(s: ^State, row: q.Row) -> bool {
	r := &s.runs[value(row, "arg")] // lifetime: replay state owns both runs.
	if reuse.store_publish(&r.pending) != .None {return false}
	s.slots[r.before_version-1] = 1
	r.phase = 4
	return true
}

record_path :: proc(s: ^State, version: int) -> string {
	key := s.keys[version-1]
	return fmt.aprintf("%s/%016x%016x%016x%016x", s.store.dir, key.a, key.b, key.c, key.d)
}

damage_action :: proc(s: ^State, row: q.Row) -> bool {
	version := value(row, "arg")
	path := record_path(s, version)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil || len(data) < 70 {return false}
	// Change a hex digit in the checksum while keeping the line format valid.
	at := len(data)-2
	data[at] = '1' if data[at] == '0' else '0'
	s.slots[version-1] = 2
	return os.write_entire_file(path, data) == nil
}

evict_action :: proc(s: ^State, row: q.Row) -> bool {
	version := value(row, "arg")
	if reuse.store_drop(s.store, s.keys[version-1]) != .None {return false}
	s.slots[version-1] = 0
	return true
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	if value(row, "ver") != version_of(s) {return false}
	for slot, i in s.slots {
		key := s.keys[i]
		record := reuse.store_lookup(s.store, key, context.allocator)
		if slot != value(row, fmt.tprintf("k%d", i+1)) || record.intact != (slot == 1) ||
		   (record.intact && !rule.same_digest(record.key, key)) {return false}
		if slot == 0 && os.exists(record_path(s, i+1)) {return false}
	}
	for r, i in s.runs {
		if r.phase != value(row, fmt.tprintf("p%d", i)) ||
		   r.before_version != value(row, fmt.tprintf("b%d", i)) ||
		   r.read_version != value(row, fmt.tprintf("r%d", i)) ||
		   r.changed != value(row, fmt.tprintf("c%d", i)) {
			return false
		}
	}
	return true
}

replay_trace :: proc(model: q.Model(State), root, trace: string) -> bool {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {return false}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	dir, err := os.make_directory_temp(root, "native-reuse.", context.allocator)
	if err != nil {return false}
	defer os.remove_all(dir)
	state := State{dir = dir, input = fmt.aprintf("%s/input", dir), store = {dir = fmt.aprintf("%s/store", dir)}}
	defer for &r in state.runs {reuse.store_discard(&r.pending)}
	return q.replay(model, &state, trace)
}

main :: proc() {
	model := q.Model(State){
		selector = "op",
		actions = {"init" = init_action, "edit" = edit_action, "begin" = begin_action, "finish" = finish_action,
		           "write" = write_action, "publish" = publish_action, "damage" = damage_action, "evict" = evict_action},
		matches = matches,
	}
	defer delete(model.actions)
	root := os.get_env_alloc("RAVEN_RUN_DIR", context.allocator)
	if root == "" {root = ".raven"}
	if len(os.args) < 2 {os.exit(2)}
	for path in os.args[1:] {
		if !replay_trace(model, root, path) {os.exit(1)}
		free_all(context.temp_allocator)
	}
	fmt.println("Replayed", len(os.args)-1, "traces")
}
