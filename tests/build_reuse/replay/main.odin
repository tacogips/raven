#+feature dynamic-literals
package main

import "core:bytes"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import q "../../../quint-odin"
import "../../../reuse"
import rule "../../../reuse/rule"

MIB :: 1 << 20
NAME :: "test"
INPUTS :: rule.Inputs{known = true, key = {a = 1}}

Caller :: struct {
	phase, held: int,
	fresh: bool,
	key: reuse.File_Lock,
	work: reuse.Work,
	program: reuse.Program,
}
State :: struct {
	store: reuse.Program_Store,
	callers: [2]Caller,
	products: [3]rule.Digest,
	payloads: [3][]byte, // lifetime: bytes owned by the trace arena.
	needless: int,
}

value :: proc(row: q.Row, field: string) -> int {
	n, ok := q.integer(row[field])
	return int(n) if ok else -1
}

object_path :: proc(s: ^State, i: int) -> string {
	d := s.products[i-1]
	return fmt.tprintf("%s/objects/%016x%016x%016x%016x", s.store.dir, d.a, d.b, d.c, d.d)
}

which :: proc(s: ^State, product: rule.Product) -> int {
	if product.size == 0 {return 0}
	for d, i in s.products {
		if rule.same_digest(d, product.digest) {return i+1}
	}
	return -1
}

payload :: proc(i: int) -> ([]byte, bool) {
	size := 2*MIB if i == 3 else MIB
	data, err := make([]byte, len(NAME)+1+size, context.allocator)
	if err != nil {return nil, false}
	copy(data, NAME)
	mem.set(raw_data(data[len(NAME)+1:]), byte(i), size)
	return data, true
}

clear_caller :: proc(c: ^Caller) {
	reuse.program_close(&c.program)
	reuse.work_discard(&c.work)
	reuse.file_unlock(&c.key)
	c^ = {}
}

step :: proc(s: ^State, row: q.Row) -> bool {
	op, ok := row["op"].(string)
	if !ok {return false}
	arg := value(row, "arg")
	if op == "init" {
		for &digest, i in s.products {
			data, made := payload(i+1)
			if !made {return false}
			digest = reuse.content_digest(string(data))
			s.payloads[i] = data[len(NAME)+1:]
		}
		return true
	}
	if op == "remove" {
		if arg < 1 || arg > 3 {return false}
		mark := fmt.tprintf("%s/printed", object_path(s, arg))
		if err := os.remove(mark); err != nil && err != .Not_Exist {return false}
		return reuse.program_remove(s.store, s.products[arg-1], context.allocator) == .Removed
	}
	number := arg%10
	if number < 1 || number > 2 {return false}
	c := &s.callers[number-1] // lifetime: the replay state owns both callers.
	switch op {
	case "hit", "want", "share", "begin":
		second := op == "share" || op == "begin"
		if second {
			lock, status := reuse.key_lock(s.store, INPUTS.key, false, context.allocator)
			if status != .Locked {return false}
			c.key = lock
		} else {
			c.fresh = arg >= 10
		}
		program: reuse.Program
		found: bool
		if second {
			program, found = reuse.program_after_key(s.store, c.fresh, INPUTS, NAME, context.allocator)
		} else {
			program, found = reuse.program_open(s.store, c.fresh, INPUTS, NAME, context.allocator)
		}
		if found {
			c.program = program
			c.held = which(s, program.product)
			c.phase = 4
			reuse.file_unlock(&c.key)
		} else if second {
			work, err := reuse.work_begin(s.store, NAME, context.allocator)
			if err != .None {return false}
			c.work = work
			c.phase = 2
		} else {
			c.phase = 1
		}
	case "compile":
		if !c.fresh {
			existing, found := reuse.program_open(s.store, false, INPUTS, NAME, context.allocator)
			if found {s.needless = 1; reuse.program_close(&existing)}
		}
		c.held = arg/10
		if c.held < 1 || c.held > 3 {return false}
		if os.write_entire_file(c.work.program, s.payloads[c.held-1]) != nil {return false}
		c.phase = 3
	case "publish", "full":
		program, err := reuse.program_publish(s.store, &c.work, rule.record_of(.Passed, INPUTS), NAME, "replay", context.allocator)
		reuse.file_unlock(&c.key)
		if err == .Full {
			c.phase, c.fresh, c.held = 6, false, 0
		} else if err == .None {
			c.phase = 4
			c.fresh = false
			c.program = program
			c.held = which(s, program.product)
			marker := fmt.tprintf("%s/printed", object_path(s, c.held))
			if remove_err := os.remove(marker); remove_err != nil && remove_err != .Not_Exist {return false}
			if reuse.program_remove(s.store, program.product.digest, context.allocator) != .In_Use {return false}
			if mark := reuse.program_printed(program); mark != .None {
				fmt.eprintln("marking program:", mark, program.path)
				return false
			}
		} else {
			fmt.eprintln("publishing program:", err, c.held)
			return false
		}
	case "broken":
		clear_caller(c)
		c.phase = 5
	case "leave":
		clear_caller(c)
	case:
		return false
	}
	return true
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	_, product := reuse.store_lookup_program(reuse.Store{dir = s.store.dir}, INPUTS.key, context.allocator)
	if which(s, product) != value(row, "entry") || s.needless != value(row, "needless") {
		fmt.eprintln("record names program", which(s, product), "needless", s.needless)
		return false
	}
	for _, i in s.products {
		if int(os.is_directory(object_path(s, i+1))) != value(row, fmt.tprintf("o%d", i+1)) {return false}
	}
	owner := 0
	for c, i in s.callers {
		if c.phase != value(row, fmt.tprintf("p%d", i+1)) ||
		   c.held != value(row, fmt.tprintf("h%d", i+1)) ||
		   int(c.fresh) != value(row, fmt.tprintf("f%d", i+1)) {return false}
		if c.key != 0 {
			if owner != 0 {return false}
			owner = i+1
		}
		if c.phase == 4 {
			data, err := os.read_entire_file(c.program.path, context.allocator)
			if err != nil {return false}
			defer delete(data)
			if u64(len(data)) != c.program.product.size ||
			   !bytes.equal(data, s.payloads[c.held-1]) {return false}
		}
	}
	probe, status := reuse.key_lock(s.store, INPUTS.key, false, context.allocator)
	reuse.file_unlock(&probe)
	return owner == value(row, "owner") && status == (.Busy if owner != 0 else .Locked)
}

replay_trace :: proc(root, trace: string) -> bool {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {return false}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	dir, err := os.make_directory_temp(root, "program-replay.", context.allocator)
	if err != nil {return false}
	defer os.remove_all(dir)
	state := State{store = {dir = dir, limit = 2*MIB}}
	defer for &c in state.callers {clear_caller(&c)}
	model := q.Model(State){selector = "op", actions = {
		"init" = step, "hit" = step, "want" = step, "share" = step, "begin" = step, "compile" = step,
		"publish" = step, "full" = step, "broken" = step, "remove" = step, "leave" = step,
	}, matches = matches}
	return q.replay(model, &state, trace)
}

main :: proc() {
	if len(os.args) < 3 {os.exit(2)}
	for trace in os.args[2:] {
		if !replay_trace(os.args[1], trace) {os.exit(1)}
	}
}
