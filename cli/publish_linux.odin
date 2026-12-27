#+build linux
package main

foreign import libc "system:c"

foreign libc {
	renameat2 :: proc(old_dir: i32, from: cstring, new_dir: i32, to: cstring, flags: u32) -> i32 ---
}

AT_FDCWD_LINUX :: i32(-100)
RENAME_NOREPLACE :: u32(1)

// The errno of an atomic rename that replaces nothing; 0 on success.
rename_exclusive_errno :: proc(source, destination: cstring) -> int {
	if renameat2(AT_FDCWD_LINUX, source, AT_FDCWD_LINUX, destination, RENAME_NOREPLACE) != 0 {return last_errno()}
	return 0
}
