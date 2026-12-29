#+build windows
package main

migration_guard :: proc() -> int {return 0}
migration_release :: proc(old: int) {}

migrate_pair :: proc(x: ^Attempt, fs: Fs_Ops, local, paired, target: string) -> bool {
	return raise(x, Text_Error{kind = "OSError", message = "exclusive rename unavailable"})
}

system_fs_ops :: proc() -> Fs_Ops {
	return Fs_Ops {
		unlink = proc(data: rawptr, path: string) -> Text_Error {return remove_file(path)},
		mkdir = proc(data: rawptr, path: string) -> Text_Error {return make_dir(path)},
		symlink = proc(data: rawptr, target, path: string) -> Text_Error {return make_link(target, path)},
	}
}
