package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "../../../formal"
import "../../../reuse"

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {os.exit(1)}
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	collections, collection_err := make([]formal.Path_Pair, len(os.args)-2, a)
	if collection_err != nil {os.exit(1)}
	for arg, i in os.args[2:] {
		equal := strings.index_byte(arg, '=')
		if equal <= 0 || equal == len(arg)-1 {os.exit(2)}
		collections[i] = {arg[:equal], arg[equal+1:]}
	}
	cache, err := reuse.cache_make(a)
	if err != nil {os.exit(1)}
	c, cap_err := reuse.capture_make(&cache, a)
	if cap_err != nil {os.exit(1)}
	reuse.add_odin(&c, os.args[1], collections)
	if !reuse.capture_end(&c).known {
		fmt.eprintln(c.reason)
		os.exit(1)
	}
	reuse.capture_files(c, proc(path: string) {fmt.println(path)})
}
