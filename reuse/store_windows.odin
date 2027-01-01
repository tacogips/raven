package reuse

import "core:mem"

@(private)
read_record :: proc(path: string, buf: []byte, allocator: mem.Allocator) -> (int, bool) {return 0, false}

@(private)
write_record_temp :: proc(dir: string, data: []byte, allocator: mem.Allocator) -> (string, Store_Error) {return "", .Io}

@(private)
remove_regular_record :: proc(path: string, allocator: mem.Allocator) -> Store_Error {return .Io}

@(private)
replace_record :: proc(temp, final: string, allocator: mem.Allocator) -> bool {return false}

private_directory :: proc(path: string, create: bool, allocator: mem.Allocator) -> bool {return false}
