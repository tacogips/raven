package reuse

import "core:mem"
import rule "rule"

file_lock :: proc(path: string, shared, wait, inherit: bool, allocator: mem.Allocator) -> (File_Lock, Lock_Result) {return 0, .Failed}
file_unlock :: proc(lock: ^File_Lock) {lock^ = 0}
@(private)
lock_fd :: proc(path: string, shared, wait, create, inherit: bool, allocator: mem.Allocator) -> (File_Lock, Lock_Result) {return 0, .Failed}
@(private)
lock_inherit :: proc(lock: File_Lock) -> bool {return false}
@(private)
program_touch :: proc(lock: File_Lock) -> bool {return false}
@(private)
program_mode :: proc(lock: File_Lock) -> bool {return false}
@(private)
program_executable :: proc(lock: File_Lock) -> bool {return false}
@(private)
program_product :: proc(lock: File_Lock, name: string) -> rule.Product {return {}}

@(private)
program_size :: proc(lock: File_Lock) -> u64 {return 0}
@(private)
program_bytes :: proc(lock: File_Lock, name: string, bytes: []byte) -> rule.Product {return {}}
