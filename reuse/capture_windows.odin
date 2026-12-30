package reuse

import "core:mem"

@(private)
capture_entry :: proc(path: string, text: bool, previous: Entry, project_root: string, allocator: mem.Allocator) -> Entry {
	return {}
}
