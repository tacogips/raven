package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import "../reuse"

Apple_Tools :: struct {
	off, asked, ok, shim_clang, read_only: bool,
	// lifetime: the command arena owns all strings, including answers from ask.
	dev, sdk, clang, dsymutil, helper, record, compiler, dir: string,
	ask: proc(path: string, args: ..string) -> (string, bool),
}

APPLE_XCRUN :: "/usr/bin/xcrun"
APPLE_SELECT :: "/usr/bin/xcode-select"
APPLE_RECORD :: "raven-apple 1"
APPLE_HELPER_XCRUN :: `#!/bin/sh
if [ "$#" = 3 ] && [ "$1" = --sdk ] && [ "$2" = macosx ] && [ "$3" = --show-sdk-path ] && [ -n "$RAVEN_SDK_PATH" ]; then
	printf '%s\n' "$RAVEN_SDK_PATH"
else
	exec /usr/bin/xcrun "$@"
fi
`
APPLE_HELPER_DSYMUTIL :: `#!/bin/sh
exec "${RAVEN_DSYMUTIL:-/usr/bin/dsymutil}" "$@"
`

apple_names_target :: proc(flags: []string) -> bool {
	for flag in flags {
		if strings.has_prefix(flag, "-target:") || strings.has_prefix(flag, "-subtarget:") {return true}
	}
	return false
}

// lifetime: the allocator owns the returned line.
apple_stat :: proc(path: string, allocator: mem.Allocator, optional := false) -> string {
	if strings.contains_any(path, "\r\n") {return ""}
	info, err := os.stat(path, allocator)
	if err != nil {
		if !optional || err != .Not_Exist {return ""}
		line, alloc_err := strings.concatenate({path, " absent\n"}, allocator)
		return line if alloc_err == nil else ""
	}
	defer os.file_info_delete(info, allocator)
	metadata: [160]byte
	fields := fmt.bprintf(metadata[:], " %d %d %d %d\n",
		info.device, info.inode, info.size, time.to_unix_nanoseconds(info.modification_time))
	if info.inode == 0 {return ""}
	line, alloc_err := strings.concatenate({path, fields}, allocator)
	return line if alloc_err == nil else ""
}

// lifetime: the allocator owns the returned text.
apple_head :: proc(dev: string, allocator: mem.Allocator) -> string {
	lines: [4]string
	for suffix, i in ([4]string{"", "/../version.plist", "/SDKs", "/Platforms/MacOSX.platform/Developer/SDKs"}) {
		path, err := strings.concatenate({dev, suffix}, allocator)
		if err != nil {return ""}
		lines[i] = apple_stat(path, allocator, optional = i != 0)
		if lines[i] == "" {return ""}
	}
	head, err := strings.concatenate(lines[:], allocator)
	return head if err == nil else ""
}

// lifetime: the allocator owns the returned text.
apple_record :: proc(dev, sdk, clang: string, allocator: mem.Allocator) -> string {
	physical, err := os.get_absolute_path(dev, allocator)
	if err != nil {return ""}
	prefix, alloc_err := strings.concatenate({physical, "/"}, allocator)
	if alloc_err != nil {return ""}
	for path in ([2]string{sdk, clang}) {
		resolved, path_err := os.get_absolute_path(path, allocator)
		if path_err != nil || !strings.has_prefix(path, prefix) ||
		   !strings.has_prefix(resolved, prefix) {return ""}
	}
	head := apple_head(dev, allocator)
	if head == "" {return ""}
	tools := dirname(clang)
	lines := [4]string{clang, "", "", ""}
	for pair, i in ([3][2]string{{tools, "/ld"}, {tools, "/dsymutil"}, {sdk, "/SDKSettings.json"}}) {
		path, path_err := strings.concatenate({pair[0], pair[1]}, allocator)
		if path_err != nil {return ""}
		lines[i+1] = path
	}
	for &line in lines {
		line = apple_stat(line, allocator)
		if line == "" {return ""}
	}
	record, record_err := strings.concatenate({
		APPLE_RECORD, "\n", dev, "\n", sdk, "\n", clang, "\n", head,
		lines[0], lines[1], lines[2], lines[3],
	}, allocator)
	return record if record_err == nil else ""
}

apple_publish :: proc(dir, path, text: string, script := false) -> bool {
	f, err := os.create_temp_file(dir, ".new.*")
	if err != nil || f == nil {return false}
	// lifetime: f owns os.name(f) until close. The command arena owns tmp.
	tmp, alloc_err := strings.clone(os.name(f), context.allocator)
	if alloc_err != nil {
		os.remove(os.name(f))
		os.close(f)
		return false
	}
	defer os.remove(tmp)
	n, write_err := os.write_string(f, text)
	close_err := os.close(f)
	if n != len(text) || write_err != nil || close_err != nil {return false}
	if script && os.chmod(tmp, {.Read_User, .Write_User, .Execute_User, .Read_Group, .Execute_Group, .Read_Other, .Execute_Other}) != nil {
		return false
	}
	return os.rename(tmp, path) == nil
}

apple_make_directory :: proc(path: string) -> bool {
	err := os.make_directory_all(path, {.Read_User, .Write_User, .Execute_User})
	return err == nil || (err == .Exist && os.is_directory(path))
}

apple_cached_text :: proc(path: string, allocator: mem.Allocator) -> string {
	info, err := os.stat(path, allocator)
	if err != nil {return ""}
	defer os.file_info_delete(info, allocator)
	if info.type != .Regular || info.size <= 0 || info.size > 32*1024 {return ""}
	text, read_err := os.read_entire_file(path, allocator)
	return string(text) if read_err == nil else ""
}

// lifetime: known belongs to the command and the result borrows the command arena.
apple_selection :: proc(known: ^Apple_Tools) -> string {
	text, ok := known.ask(APPLE_SELECT, "-p")
	return strings.trim_space(text) if ok else ""
}

// Seatbelt can deny execute access to the system shim even when the memo and
// real tool are usable. Retain its PATH position without trying to execute it.
apple_path_tool :: proc(name, shim: string, allow_override := true) -> string {
	allocator := context.allocator
	if allow_override {
		override := os.get_env_alloc(tool_env_name(name), allocator)
		if override != "" {return absolute(override)}
	}
	path := os.get_env_alloc("PATH", allocator)
	for {
		dir, sep, rest := strings.partition(path, ":")
		candidate, err := strings.concatenate({dir if dir != "" else ".", "/", name}, allocator)
		if err != nil {return ""}
		if (candidate == shim && os.is_file(shim)) || is_executable_file(candidate) {return candidate}
		if sep == "" {return ""}
		path = rest
	}
}

// lifetime: the command arena owns the content-addressed directory path.
apple_helper :: proc(dir: string, read_only: bool, allocator: mem.Allocator) -> string {
	digest := reuse.hex_digest(reuse.content_digest(APPLE_HELPER_XCRUN + APPLE_HELPER_DSYMUTIL))
	helper, err := strings.concatenate({dir, "/helper-", string(digest[:])}, allocator)
	if err != nil || (!read_only && !apple_make_directory(helper)) {return ""}
	for item in ([2][2]string{{"xcrun", APPLE_HELPER_XCRUN}, {"dsymutil", APPLE_HELPER_DSYMUTIL}}) {
		path, path_err := strings.concatenate({helper, "/", item[0]}, allocator)
		if path_err != nil {return ""}
		if apple_cached_text(path, allocator) == item[1] && is_executable_file(path) {continue}
		if read_only || !apple_publish(helper, path, item[1], script = true) {return ""}
	}
	return helper
}

// Odin tokenizes ODIN_CLANG_PATH as part of its link command.
apple_compiler_arg :: proc(path: string, allocator: mem.Allocator) -> (string, bool) {
	if strings.contains_any(path, "\"\\\r\n") {return "", false}
	if !strings.contains_any(path, " \t") {return path, true}
	arg, err := strings.concatenate({"\"", path, "\""}, allocator)
	return arg, err == nil
}

// lifetime: known belongs to the command, and allocator is its arena.
apple_tools :: proc(known: ^Apple_Tools, allocator: mem.Allocator) -> bool {
	when ODIN_OS != .Darwin {return false}
	if known.asked {return known.ok}
	known.asked = true
	if known.off {return false}
	context.allocator = allocator
	if known.ask == nil {
		if apple_path_tool("xcrun", APPLE_XCRUN) != APPLE_XCRUN ||
		   apple_path_tool("xcrun", APPLE_XCRUN, allow_override = false) != APPLE_XCRUN {return false}
	}
	if known.ask == nil {known.ask = reuse_query}
	dev := apple_selection(known)
	if !is_absolute(dev) || strings.contains_any(dev, "\r\n") {return false}
	head := apple_head(dev, allocator)
	if head == "" {return false}

	dir := known.dir
	if dir == "" {
		home := os.get_env_alloc("HOME", allocator)
		if !is_absolute(home) {return false}
		var, err := strings.concatenate({home, "/.cache/raven/apple"}, allocator)
		if err != nil {return false}
		dir = var
	}
	if strings.contains_rune(dir, ':') {return false}
	helper := ""
	if known.read_only {
		helper = apple_helper(dir, true, allocator)
		if helper == "" {return false}
	} else if !apple_make_directory(dir) {
		return false
	}

	toolchains := os.get_env_alloc("TOOLCHAINS", allocator)
	memo := ""
	if known.dir != "" || toolchains == "" || toolchains == "com.apple.dt.toolchain.XcodeDefault" {
		digest := reuse.hex_digest(reuse.content_digest(dev))
		path, err := strings.concatenate({dir, "/", string(digest[:])}, allocator)
		if err != nil {return false}
		memo = path
	}
	sdk, clang, record: string
	if memo != "" {
		text := apple_cached_text(memo, allocator)
		header, _, rest := strings.partition(text, "\n")
		saved_dev, _, tail := strings.partition(rest, "\n")
		if header == APPLE_RECORD && saved_dev == dev {
			saved_sdk, _, last := strings.partition(tail, "\n")
			saved_clang, _, _ := strings.partition(last, "\n")
			current := apple_record(dev, saved_sdk, saved_clang, allocator)
			if current != "" && current == text {
				sdk, clang, record = saved_sdk, saved_clang, current
			}
		}
	}
	publish := record == ""
	if publish {
		sdk_text, sdk_ok := known.ask(APPLE_XCRUN, "--sdk", "macosx", "--show-sdk-path")
		clang_text, clang_ok := known.ask(APPLE_XCRUN, "--sdk", "macosx", "--find", "clang")
		if !sdk_ok || !clang_ok {return false}
		sdk, clang = strings.trim_space(sdk_text), strings.trim_space(clang_text)
		record = apple_record(dev, sdk, clang, allocator)
	}
	if record == "" || apple_selection(known) != dev || apple_head(dev, allocator) != head {return false}

	if !known.read_only {
		helper = apple_helper(dir, false, allocator)
		if helper == "" {return false}
	}

	clang_path := apple_path_tool("clang", "/usr/bin/clang")
	dsymutil := apple_path_tool("dsymutil", "/usr/bin/dsymutil", allow_override = false)
	if dsymutil == "" || dsymutil == "/usr/bin/dsymutil" {
		var, dsym_err := strings.concatenate({dirname(clang), "/dsymutil"}, allocator)
		if dsym_err != nil {return false}
		dsymutil = var
	}
	if !is_executable_file(dsymutil) || !is_executable_file(clang) {return false}
	known.dev, known.sdk, known.clang = dev, sdk, clang
	known.dsymutil, known.helper, known.record = dsymutil, helper, record
	known.shim_clang = clang_path == "/usr/bin/clang" && os.get_env_alloc("ODIN_CLANG_PATH", allocator) == ""
	if known.shim_clang {
		compiler, valid := apple_compiler_arg(clang, allocator)
		if !valid {return false}
		known.compiler = compiler
	}
	known.ok = true
	if !apple_current(known) {return false}
	if publish && memo != "" && !known.read_only {_ = apple_publish(dir, memo, record)}
	return true
}

// lifetime: known belongs to the command. An invalidated snapshot stays invalid.
apple_current :: proc(known: ^Apple_Tools) -> bool {
	if known.ok && (apple_selection(known) != known.dev ||
	   apple_record(known.dev, known.sdk, known.clang, context.allocator) != known.record) {
		known.ok = false
	}
	return known.ok
}

// lifetime: known belongs to the command and allocator owns the key.
apple_key :: proc(known: ^Apple_Tools, allocator: mem.Allocator) -> string {
	if !apple_current(known) {return ""}
	dsymutil := apple_stat(known.dsymutil, allocator)
	if dsymutil == "" {return ""}
	mode := "shim-clang\n" if known.shim_clang else "other-clang\n"
	key, err := strings.concatenate({known.record, mode, dsymutil}, allocator)
	return key if err == nil else ""
}

// lifetime: allocator owns the entries, which are used only for compile children.
apple_env :: proc(a: Apple_Tools, allocator: mem.Allocator) -> (env: []string, err: mem.Allocator_Error) {
	path := os.get_env_alloc("PATH", allocator)
	_, sdk_set := os.lookup_env("SDKROOT", allocator)
	spec := [5][3]string{
		{"PATH=", a.helper, ":"},
		{"RAVEN_SDK_PATH=", a.sdk, ""},
		{"RAVEN_DSYMUTIL=", a.dsymutil, ""},
		{"ODIN_CLANG_PATH=", a.compiler, ""},
		{"SDKROOT=", a.sdk, ""},
	}
	count := 3 + int(a.compiler != "") + int(a.shim_clang && !sdk_set)
	out := make([]string, count, allocator) or_return
	i := 0
	for parts, j in spec {
		if j == 3 && a.compiler == "" || j == 4 && (!a.shim_clang || sdk_set) {continue}
		tail := path if j == 0 else ""
		out[i] = strings.concatenate({parts[0], parts[1], parts[2], tail}, allocator) or_return
		i += 1
	}
	return out, nil
}
