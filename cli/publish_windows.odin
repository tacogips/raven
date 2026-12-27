#+build windows
package main

import "core:fmt"
import "core:os"

read_file :: proc(path: string) -> (data: []byte, err: Text_Error) {
	content, read_error := os.read_entire_file(path, context.allocator)
	if read_error != nil {return nil, os_error(errno_of(read_error), path)}
	return content, {}
}

rename_exclusive :: proc(source, destination: string) -> Text_Error {
	return Text_Error{kind = "OSError", message = "exclusive rename unavailable"}
}

publish_files :: proc(files: []Output_File) -> Text_Error {
	for file in files {
		temporary := fmt.aprintf("%s.raven-%d", file.path, os.get_pid())
		if write_error := os.write_entire_file(temporary, file.data); write_error != nil {
			os.remove(temporary)
			return os_error(errno_of(write_error), file.path)
		}
		if rename_error := os.rename(temporary, file.path); rename_error != nil {
			os.remove(temporary)
			return os_error(errno_of(rename_error), file.path)
		}
	}
	return {}
}

publish_exclusive :: proc(path: string, data: []byte) -> Text_Error {
	f, open_error := os.open(path, {.Write, .Create, .Excl})
	if open_error != nil {return os_error(errno_of(open_error), path)}
	_, write_error := os.write(f, data)
	os.close(f)
	if write_error != nil {
		os.remove(path)
		return os_error(errno_of(write_error), path)
	}
	return {}
}

write_in_place :: proc(path, data: string) -> Text_Error {
	if err := os.write_entire_file(path, data); err != nil {return os_error(errno_of(err), path)}
	return {}
}
