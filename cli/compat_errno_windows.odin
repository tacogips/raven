#+build windows
package main

import "core:os"

errno_text :: proc(errno: int) -> string {
	return os.error_string(os.Platform_Error(errno))
}
