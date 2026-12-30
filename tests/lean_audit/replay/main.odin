#+feature dynamic-literals
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import q "../../../quint-odin"
import "../../../reuse"

State :: struct {
	dir: string, // lifetime: main owns this path until each replay has finished.
	pools: [3]reuse.Slot_Pool,
	slots: [2]reuse.Slot,
	owners: [2]int,
}

index_of :: proc(row: q.Row, limit: int) -> (int, bool) {
	n, ok := q.integer(row["arg"])
	if !ok || n < 1 || n > i64(limit) {return 0, false}
	return int(n)-1, true
}

init :: proc(s: ^State, row: q.Row) -> bool {
	for &pool in s.pools {pool = {dir = s.dir, count = 2, allocator = context.allocator}}
	return true
}

take :: proc(s: ^State, row: q.Row, wanted: reuse.Slot_Result) -> bool {
	pool, ok := index_of(row, len(s.pools))
	if !ok {return false}
	slot, result := reuse.slot_try(&s.pools[pool])
	if result == .Got {
		s.slots[slot.index] = slot
		s.owners[slot.index] = pool + 1
	}
	if result != wanted {fmt.eprintfln("run %d: got %v, expected %v", pool+1, result, wanted)}
	return result == wanted
}

got :: proc(s: ^State, row: q.Row) -> bool {return take(s, row, .Got)}
wait :: proc(s: ^State, row: q.Row) -> bool {return take(s, row, .Waiting)}

finish :: proc(s: ^State, row: q.Row) -> bool {
	index, ok := index_of(row, len(s.slots))
	if !ok || s.owners[index] == 0 {return false}
	reuse.slot_release(&s.slots[index])
	s.owners[index] = 0
	return true
}

leave :: proc(s: ^State, row: q.Row) -> bool {
	pool, ok := index_of(row, len(s.pools))
	if !ok || s.pools[pool].ticket == 0 {return false}
	reuse.slot_leave(&s.pools[pool])
	return true
}

crash :: proc(s: ^State, row: q.Row) -> bool {
	pool, ok := index_of(row, len(s.pools))
	if !ok {return false}
	reuse.file_unlock(&s.pools[pool].ticket)
	s.pools[pool].number = 0
	for owner, index in s.owners {
		if owner != pool+1 {continue}
		reuse.file_unlock(&s.slots[index].lock)
		s.owners[index] = 0
	}
	return true
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	for name, i in ([]string{"s1", "s2"}) {
		want, ok := q.integer(row[name])
		if !ok || want != i64(s.owners[i]) ||
			reuse.slot_taken(s.dir, i, context.allocator) != (want != 0) {return false}
	}
	queue: [3]int
	count := 0
	for p, i in s.pools {
		if p.ticket == 0 {continue}
		at := count
		for at > 0 && s.pools[queue[at-1]-1].number > p.number {
			queue[at] = queue[at-1]
			at -= 1
		}
		queue[at] = i+1
		count += 1
	}
	for name, i in ([]string{"q1", "q2", "q3"}) {
		want, ok := q.integer(row[name])
		if !ok || want != i64(queue[i]) {return false}
	}
	return true
}

replay_one :: proc(model: q.Model(State), root, path: string) -> bool {
	dir, err := os.make_directory_temp(root, "slots.", context.allocator)
	if err != nil {return false}
	defer delete(dir)
	defer os.remove_all(dir)
	state := State{dir = dir}
	ok := q.replay(model, &state, path)
	for &slot in state.slots {reuse.slot_release(&slot)}
	for &pool in state.pools {reuse.slot_leave(&pool)}
	return ok
}

// Two copies of this process exercise removal of an older ticket while slot_try scans.
churn :: proc(dir: string, count: int) -> int {
	pool := reuse.Slot_Pool{dir = dir, count = 1, allocator = context.allocator}
	defer reuse.slot_leave(&pool)
	for i in 0 ..< count {
		slot, result := reuse.slot_try(&pool)
		if result == .Failed {return 1}
		if result == .Got {reuse.slot_release(&slot)}
		if i%3 != 0 {reuse.slot_leave(&pool)}
	}
	return 0
}

main :: proc() {
	if len(os.args) < 3 {os.exit(2)}
	if os.args[1] == "--churn" && len(os.args) == 4 {
		count, ok := strconv.parse_int(os.args[3])
		if !ok || count < 1 {os.exit(2)}
		os.exit(churn(os.args[2], count))
	}
	model := q.Model(State){
		selector = "op", actions = {"init" = init, "got" = got, "wait" = wait, "finish" = finish,
			"leave" = leave, "crash" = crash}, matches = matches,
	}
	defer delete(model.actions)
	for path in os.args[2:] {
		if !replay_one(model, os.args[1], path) {os.exit(1)}
		free_all(context.temp_allocator)
	}
	fmt.println("Replayed", len(os.args)-2, "traces")
}
