package reuse

import "core:mem"

@(private)
capture_entry :: proc(path: string, text: bool, previous: Entry, project_root: string, allocator: mem.Allocator) -> Entry {
	return {}
}

@(private)
foreign_thin_archive :: proc(path: string, allocator: mem.Allocator) -> bool {
	return true
}
