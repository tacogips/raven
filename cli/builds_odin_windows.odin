package main

import "../reuse"

odin_compile_slot :: proc(slots: int) -> (reuse.File_Lock, bool) {return 0, false}
supervise :: proc(path: string, arguments: []string, program: reuse.Program = {}) -> int {return 1}
odin_exec_program :: proc(p: reuse.Program, args: []string, complete := false) -> int {return 1}
build_odin_destination :: proc(path, store: string) -> string {return ""}
copy_odin_program :: proc(p: reuse.Program, destination: string) -> bool {return false}
