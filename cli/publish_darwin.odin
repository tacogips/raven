#+build darwin
package main

foreign import libc "system:System"

foreign libc {
	renamex_np :: proc(from, to: cstring, flags: u32) -> i32 ---
}

RENAME_EXCL :: u32(4)

// The errno of an atomic rename that replaces nothing; 0 on success.
rename_exclusive_errno :: proc(source, destination: cstring) -> int {
	if renamex_np(source, destination, RENAME_EXCL) != 0 {return last_errno()}
	return 0
}
