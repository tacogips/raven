#+build linux, darwin
package main

import "core:os"
import "core:strings"
import "core:sys/posix"

ir_link_is_regular :: proc(path: string) -> bool {
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	info: posix.stat_t
	return posix.stat(cpath, &info) == .OK && posix.S_ISREG(info.st_mode)
}

// The worker opens the named file in place. Check the managed placement at each
// final-component link before following it, including the file it ultimately names.
ir_prepare_linked_output :: proc(path: string) -> int {
	target := path
	for _ in 0..<40 {
		info, _ := stat_entry(target, false)
		parent := dirname(target)
		destination := parent
		if info.kind == .Missing || info.kind == .Directory || ir_is_slot_entry(target, parent, info) {
			destination = target
		}
		if _, code := prepare_managed_directory(destination); code != 0 {return code}
		if info.kind != .Symlink {return 0}
		next, link_error := read_link(target)
		if link_error != 0 {return report_uncaught(os_error(link_error, target))}
		target = next if is_absolute(next) else join_path(parent, next)
	}
	return report_uncaught(os_error(int(posix_errno_value(.ELOOP)), path))
}

// Keep the reserved name when the slot is a file or a link. Compare the entries
// without following the final component on case-insensitive filesystems.
ir_is_slot_entry :: proc(path, parent: string, info: Entry_Stat) -> bool {
	name := basename(path)
	slot := strings.to_lower(name)
	if slot != ".raven" && slot != "_apalache-out" {return false}
	resolved, err := os.get_absolute_path(parent, context.allocator)
	if err != nil || resolved != working_directory() {return false}
	if name == slot {return true}
	canonical, _ := stat_entry(slot, false)
	same, _ := same_identity(info, canonical)
	return same
}
