#+build windows
package main

import "core:fmt"
import win32 "core:sys/windows"

foreign import init_kernel32 "system:kernel32.lib"

foreign init_kernel32 {
	@(private = "file", link_name = "CreateMutexW")
	create_init_mutex :: proc "stdcall" (attributes: win32.LPSECURITY_ATTRIBUTES, owner: win32.BOOL, name: win32.LPCWSTR) -> win32.HANDLE ---
	@(private = "file", link_name = "ReleaseMutex")
	release_init_mutex :: proc "stdcall" (mutex: win32.HANDLE) -> win32.BOOL ---
}

@(private = "file")
init_lock_win_error :: proc(operation: string) -> string {
	code := win32.GetLastError()
	return fmt.aprintf("%s failed (Windows error %d)", operation, code)
}

@(private = "file")
init_directory_identity :: proc() -> (identity: win32.FILE_ID_INFO, err: string) {
	path := win32.utf8_to_wstring(".")
	sharing := win32.FILE_SHARE_READ | win32.FILE_SHARE_WRITE | win32.FILE_SHARE_DELETE
	dir := win32.CreateFileW(path, win32.FILE_READ_ATTRIBUTES, sharing, nil, win32.OPEN_EXISTING, win32.FILE_FLAG_BACKUP_SEMANTICS, nil)
	if dir == win32.INVALID_HANDLE_VALUE {return {}, init_lock_win_error("CreateFileW")}
	defer win32.CloseHandle(dir)
	if !win32.GetFileInformationByHandleEx(dir, .FileIdInfo, &identity, size_of(identity)) {
		return {}, init_lock_win_error("GetFileInformationByHandleEx")
	}
	return identity, ""
}

@(private)
lock_init_project :: proc() -> (win32.HANDLE, string) {
	identity, err := init_directory_identity()
	if err != "" {return nil, err}
	file_id := transmute([2]u64)identity.FileId.Identifier
	name := fmt.aprintf("Local:\\RavenInit-%016x-%016x%016x", identity.VolumeSerialNumber, file_id[0], file_id[1])
	mutex := create_init_mutex(nil, false, win32.utf8_to_wstring(name))
	if mutex == nil {return nil, init_lock_win_error("CreateMutexW")}

	WAIT_ABANDONED :: win32.DWORD(0x80)
	result := win32.WaitForSingleObject(mutex, win32.INFINITE)
	if result == win32.WAIT_OBJECT_0 || result == WAIT_ABANDONED {return mutex, ""}
	reason := init_lock_win_error("WaitForSingleObject") if result == win32.WAIT_FAILED else fmt.aprintf("unexpected mutex wait result %d", result)
	win32.CloseHandle(mutex)
	return nil, reason
}

@(private)
unlock_init_project :: proc(mutex: win32.HANDLE) {
	release_init_mutex(mutex)
	win32.CloseHandle(mutex)
}
