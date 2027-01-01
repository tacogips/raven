#+feature dynamic-literals
#+build !windows
package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import q "../../../quint-odin"
import "../../../reuse"
import rule "../../../reuse/rule"

Run :: struct {
	phase, before_slot: int,
	changed: bool,
	before: rule.Inputs,
	pending: reuse.Pending,
}

State :: struct {
	dir: string,
	stores: [2]reuse.Store,
	runs: [2]Run,
	keys: [4]rule.Digest,
	bound: bool,
}

// lifetime: state owns both checkout paths and the store path.
capture :: proc(s: ^State, at: int) -> rule.Inputs {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {return {}}
	defer virtual.arena_destroy(&arena)
	allocator := virtual.arena_allocator(&arena)
	cwd, cwd_err := os.get_working_directory(allocator)
	if cwd_err != nil || os.set_working_directory(s.stores[at].origin) != nil {return {}}
	cache, ce := reuse.cache_make(allocator)
	inputs: rule.Inputs
	if ce == nil {
		cache.project_root = s.stores[at].origin
		c, err := reuse.capture_make(&cache, allocator)
		if err == nil {
			reuse.add_required_file(&c, "input")
			reuse.add_value(&c, "project", s.stores[at].origin if s.bound else "project")
			inputs = reuse.capture_end(&c)
		}
	}
	if os.set_working_directory(cwd) != nil {return {}}
	return inputs
}

value :: proc(row: q.Row, name: string) -> int {
	n, ok := q.integer(row[name])
	return int(n) if ok else -1
}

// lifetime: s owns the checkout paths. The returned path belongs to the replay arena.
input :: proc(s: ^State, at: int) -> string {return fmt.aprintf("%s/input", s.stores[at].origin)}

version_of :: proc(s: ^State, at: int) -> int {
	bytes, err := os.read_entire_file(input(s, at), context.temp_allocator)
	if err != nil || len(bytes) != 1 {return 0}
	return int(bytes[0]-'0')
}

replace_input :: proc(s: ^State, at, version: int) -> bool {
	name := fmt.aprintf("%s/next", s.stores[at].origin)
	return os.write_entire_file(name, fmt.aprint(version)) == nil && os.rename(name, input(s, at)) == nil
}

init_action :: proc(s: ^State, row: q.Row) -> bool {
	bound, ok := row["bound"].(bool)
	if !ok {return false}
	s.bound = bound
	for at in 0..<2 {
		for v in 1..=2 {
			if !replace_input(s, at, v) {return false}
			s.bound = bound || at == 1
			current := capture(s, at)
			if !current.known {return false}
			s.keys[at*2+v-1] = current.key
		}
		if !replace_input(s, at, 1) {return false}
	}
	s.bound = bound
	return true
}

edit_action :: proc(s: ^State, row: q.Row) -> bool {
	at := value(row, "arg")
	if at < 0 || at > 1 || !replace_input(s, at, 3-version_of(s, at)) {return false}
	// lifetime: replay state owns both runs.
	run := &s.runs[at]
	run.changed = run.changed || run.phase == 1 || run.phase == 2
	return true
}

begin_action :: proc(s: ^State, row: q.Row) -> bool {
	arg := value(row, "arg")
	at := arg%10
	if at < 0 || at > 1 {return false}
	now := capture(s, at)
	if !now.known {return false}
	slot := version_of(s, at) + (2 if s.bound && at == 1 else 0)
	hits: [1]bool
	if arg < 10 && reuse.store_use(s.stores[at], {now.key}, hits[:], context.allocator) != .None {return false}
	s.runs[at] = Run{phase = 5 if hits[0] else 1, before_slot = slot, before = now}
	return true
}

finish_action :: proc(s: ^State, row: q.Row) -> bool {
	at := value(row, "arg")
	if at < 0 || at > 1 {return false}
	// lifetime: replay state owns both runs.
	run := &s.runs[at]
	good := version_of(s, at) == 1 && (!s.bound || at == 0)
	run.phase = 2 if good else 6
	return good || reuse.store_drop(s.stores[at], run.before.key) == .None
}

write_action :: proc(s: ^State, row: q.Row) -> bool {
	at := value(row, "arg")
	if at < 0 || at > 1 {return false}
	// lifetime: replay state owns both runs.
	run := &s.runs[at]
	run.phase = 4
	after := capture(s, at)
	if !after.known {return false}
	if !rule.may_store(.Passed, run.before, after) {return true}
	pending, err := reuse.store_begin(s.stores[at], rule.record_of(.Passed, run.before), "model pass", context.allocator)
	if err != .None {return false}
	run.pending = pending
	run.phase = 3
	return run.pending.temp != s.runs[1-at].pending.temp
}

publish_action :: proc(s: ^State, row: q.Row) -> bool {
	at := value(row, "arg")%10
	if at < 0 || at > 1 {return false}
	// lifetime: replay state owns both runs.
	run := &s.runs[at]
	if reuse.store_publish(&run.pending) != .None {return false}
	run.phase = 4
	return true
}

crash_action :: proc(s: ^State, row: q.Row) -> bool {
	at := value(row, "arg")%10
	if at < 0 || at > 1 {return false}
	// Forget the pending file and leave cleanup to the store as on process death.
	if s.runs[at].phase == 3 && !os.is_file(s.runs[at].pending.temp) {return false}
	s.runs[at] = {}
	return true
}

prune_action :: proc(s: ^State, row: q.Row) -> bool {
	slot := value(row, "arg")-1
	if slot < 0 || slot >= len(s.keys) {return false}
	store := s.stores[slot/2]
	wire := reuse.hex_digest(s.keys[slot])
	path, err := strings.clone_to_cstring(fmt.aprintf("%s/%s", store.dir, string(wire[:])), context.allocator)
	if err != nil {return false}
	defer delete(path)
	old := posix.timespec{tv_sec = posix.time_t(time.to_unix_seconds(time.now()) - reuse.STORE_LIVE_SECONDS - 3600)}
	times := [2]posix.timespec{old, old}
	if posix.utimensat(posix.AT_FDCWD, path, &times, {}) != .OK {return false}
	keep: [3]rule.Digest
	i := 0
	for key, k in s.keys {
		if k != slot && !rule.same_digest(key, s.keys[slot]) {keep[i] = key; i += 1}
	}
	return reuse.store_prune(store, keep[:i], 0, context.allocator) == .None
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	for key, i in s.keys {
		owner := 0
		record, origin := reuse.store_lookup_from(s.stores[i/2], key, context.allocator)
		if record.intact {
			for store, j in s.stores {
				if origin == store.origin {owner = j+1; break}
			}
			if owner == 0 {return false}
		}
		if value(row, fmt.tprintf("k%d", i+1)) != owner {return false}
	}
	for run, i in s.runs {
		changed, ok := row[fmt.tprintf("c%d", i)].(bool)
		if !ok || run.changed != changed ||
		   version_of(s, i) != value(row, fmt.tprintf("v%d", i)) ||
		   run.phase != value(row, fmt.tprintf("p%d", i)) ||
		   run.before_slot != value(row, fmt.tprintf("b%d", i)) {return false}
	}
	return true
}

replay_trace :: proc(model: q.Model(State), root, trace: string) -> bool {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {return false}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	dir, err := os.make_directory_temp(root, "shared-passes.", context.allocator)
	if err != nil {return false}
	defer os.remove_all(dir)
	state := State{dir = dir}
	for &store, i in state.stores {
		store = {dir = fmt.aprintf("%s/store", dir), origin = fmt.aprintf("%s/checkout %d", dir, i)}
		if os.make_directory(store.origin) != nil {return false}
	}
	return q.replay(model, &state, trace)
}

main :: proc() {
	if len(os.args) == 3 && os.args[1] == "--prune" {
		fmt.println("pruning")
		os.exit(0 if reuse.store_prune({dir = os.args[2], origin = "/replay"}, nil, 0, context.allocator) == .None else 1)
	}
	model := q.Model(State){
		selector = "op",
		actions = {"init" = init_action, "edit" = edit_action, "begin" = begin_action, "finish" = finish_action,
		           "write" = write_action, "publish" = publish_action, "crash" = crash_action, "prune" = prune_action},
		matches = matches,
	}
	defer delete(model.actions)
	root := os.get_env_alloc("RAVEN_RUN_DIR", context.allocator)
	if root == "" || len(os.args) < 2 {os.exit(2)}
	for path in os.args[1:] {
		if !replay_trace(model, root, path) {os.exit(1)}
		free_all(context.temp_allocator)
	}
	fmt.println("Replayed", len(os.args)-1, "shared-pass traces")
}
