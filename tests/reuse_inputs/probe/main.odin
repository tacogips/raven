package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "../../../formal"
import "../../../reuse"

run :: proc(args: []string) -> int {
	if len(args) < 2 {return 2}
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {return 1}
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	cache, err := reuse.cache_make(a)
	if err != nil {return 1}
	capture, cap_err := reuse.capture_make(&cache, a)
	if cap_err != nil {return 1}
	defer reuse.capture_destroy(&capture)
	reason := ""
	switch args[0] {
	case "odin":
		collections, alloc_err := make([]formal.Path_Pair, len(args)-2, a)
		if alloc_err != nil {return 1}
		for arg, i in args[2:] {
			equal := strings.index_byte(arg, '=')
			if equal <= 0 || equal == len(arg)-1 {return 2}
			collections[i] = {arg[:equal], arg[equal+1:]}
		}
		use := reuse.add_odin(&capture, args[1], collections, ordinary_program = true)
		reason = use.runtime
	case "lean":
		if len(args) < 3 || len(args) > 4 || (len(args) == 4 && args[3] != "strict") {return 2}
		reuse.add_lean(&capture, args[1], args[2], compiled_only = len(args) == 3)
	case:
		return 2
	}
	inputs := reuse.capture_end(&capture)
	if inputs.known && reason == "" {
		fmt.printf("known %v\n", inputs.key)
	} else {
		fmt.println("unknown")
	}
	if reason == "" {reason = capture.reason}
	if reason == "" {fmt.println("reason")} else {fmt.println("reason", reason)}
	return 0
}

main :: proc() {
	os.exit(run(os.args[1:]))
}
