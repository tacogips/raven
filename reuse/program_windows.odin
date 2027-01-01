package reuse

import "core:mem"
import "core:os"
import "core:time"
import rule "rule"

file_lock :: proc(path: string, shared, wait, inherit: bool, allocator: mem.Allocator) -> (File_Lock, Lock_Result) {return 0, .Failed}
file_unlock :: proc(lock: ^File_Lock) {lock^ = 0}
@(private)
lock_fd :: proc(path: string, shared, wait, create, inherit: bool, allocator: mem.Allocator, errno: ^i32 = nil) -> (File_Lock, Lock_Result) {return 0, .Failed}
@(private)
lock_inherit :: proc(lock: File_Lock) -> bool {return false}
@(private)
program_touch :: proc(lock: File_Lock, errno: ^i32 = nil) -> bool {return false}
@(private)
program_mode :: proc(lock: File_Lock, errno: ^i32 = nil) -> bool {return false}
@(private)
program_executable :: proc(lock: File_Lock) -> bool {return false}
@(private)
program_product :: proc(lock: File_Lock, name: string, fault: ^Program_Fault = nil, path := "") -> rule.Product {return {}}

@(private)
program_size :: proc(lock: File_Lock) -> u64 {return 0}
@(private)
program_bytes :: proc(lock: File_Lock, name: string, bytes: []byte) -> rule.Product {return {}}

@(private)
STORE_NOENT :: i32(2)
@(private)
STORE_NOMEM :: i32(8)
@(private)
STORE_NOTDIR :: i32(267)
@(private)
STORE_IO :: i32(1117)
@(private)
STORE_OVERFLOW :: i32(534)

@(private)
store_errno :: proc(err: os.Error) -> i32 {
	if n, ok := os.is_platform_error(err); ok {return n}
	return STORE_IO
}

@(private)
store_names :: proc(path: string, allocator: mem.Allocator) -> ([dynamic]string, i32) {return nil, STORE_IO}

@(private)
store_stat :: proc(path: string, allocator: mem.Allocator) -> (os.File_Info, i32) {return {}, STORE_IO}

@(private)
store_free :: proc(path: string, allocator: mem.Allocator) -> (u64, bool) {return 0, false}

@(private)
store_rename :: proc(from, to: string, allocator: mem.Allocator) -> i32 {return STORE_IO}

@(private)
program_last_use :: proc(lock: File_Lock) -> (time.Time, i32) {return {}, STORE_IO}
