package main

import "core:bytes"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:time"
import "../../../reuse"

SIZE :: 64*1024
LIMIT :: 1024*1024

// lifetime: the worker owns fault through the diagnostic.
report :: proc(step: string, err: reuse.Program_Error, fault: ^reuse.Program_Fault) -> bool {
	fmt.eprintfln("%s %v %s %s errno %d", step, err, fault.operation, reuse.fault_path(fault), fault.errno)
	return false
}

build_one :: proc(store: reuse.Program_Store, data: []byte, discard: bool) -> bool {
	a := context.allocator
	fault: reuse.Program_Fault
	work, start := reuse.work_begin(store, "app", a, &fault)
	if start != .None {return report("work_begin", start, &fault)}
	defer reuse.work_discard(&work)
	if err := os.write_entire_file(work.program, data); err != nil {
		fmt.eprintln("write fixture:", err)
		return false
	}
	if discard {return true}
	program, result := reuse.program_publish(store, &work, {}, "app", "stress", a, unshared = false, fault = &fault)
	if result != .None {return report("program_publish", result, &fault)}
	defer reuse.program_close(&program)
	actual, read_err := os.read_entire_file(program.path, a)
	if read_err != nil {
		fmt.eprintln("read published program:", read_err)
		return false
	}
	defer delete(actual, a)
	if !bytes.equal(actual, data) {
		fmt.eprintln("wrong bytes in", program.path)
		return false
	}
	return true
}

probe :: proc(store: reuse.Program_Store, crash: bool) -> bool {
	a := context.allocator
	fault: reuse.Program_Fault
	work, err := reuse.work_begin(store, "app", a, &fault)
	if err != .None {return report("work_begin", err, &fault)}
	defer reuse.work_discard(&work)
	if crash {
		if os.write_entire_file(work.program, "interrupted output") != nil {return false}
		time.sleep(60*time.Second)
		return false
	}
	root, name := os.split_path(work.dir)
	entries, list_err := os.read_directory_by_path(root, -1, a)
	if list_err != nil {return false}
	defer os.file_info_slice_delete(entries, a)
	if len(entries) == 1 && entries[0].name == name {return true}
	fmt.eprintln("abandoned work after cleanup:", len(entries), "entries")
	return false
}

main :: proc() {
	if len(os.args) != 4 {os.exit(2)}
	store := reuse.Program_Store{dir = os.args[1], limit = LIMIT}
	switch os.args[2] {
	case "crash", "clean":
		if !probe(store, os.args[2] == "crash") {os.exit(1)}
	case:
		id, ok := strconv.parse_u64(os.args[2], 10)
		if !ok || id > 7 {os.exit(2)}
		data: [SIZE]byte
		published, discarded: int
		for i := u64(0); !os.exists(os.args[3]); i += 1 {
			mem.set(&data[0], byte(id), len(data))
			for j in 0..<8 {data[j] = byte(i >> uint(8*j))}
			discard := i%5 == 0
			if !build_one(store, data[:], discard) {os.exit(1)}
			if discard {discarded += 1} else {published += 1}
			free_all(context.temp_allocator)
		}
		fmt.printfln("%d %d", published, discarded)
	}
}
