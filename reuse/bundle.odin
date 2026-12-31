package reuse

import "core:compress"
import "core:compress/deflate"
import "core:mem"
import "core:strconv"
import "core:strings"

Bundle_File :: struct {
	name: string,
	data: []byte,
}

@(private = "file")
BUNDLE_HEADER :: "raven-bundle 1 "

@(private = "file")
bundle_name :: proc(name: string) -> bool {
	dir, _, base := strings.partition(name, "/")
	return (dir == "random" || dir == "runs") && strings.has_suffix(base, ".itf.json") &&
	       base[0] != '.' && !strings.contains_rune(base, '/') && input_name_valid(base)
}

@(private = "file")
bundle_number :: proc(text: string) -> (u64, bool) {
	if text == "" || (len(text) > 1 && text[0] == '0') {return 0, false}
	for b in transmute([]byte)text {
		if b < '0' || b > '9' {return 0, false}
	}
	return strconv.parse_u64(text, 10)
}

// lifetime: the returned bytes belong to allocator. Files and too_large borrow caller storage.
bundle_encode :: proc(files: []Bundle_File, allocator: mem.Allocator, limit := max(int), too_large: ^bool = nil) -> ([]byte, mem.Allocator_Error) {
	digits: [32]byte
	count, _ := strconv.write_int(digits[:], i64(len(files)), 10)
	size := len(BUNDLE_HEADER) + len(count) + 1
	if too_large != nil {too_large^ = false}
	if size > limit {
		if too_large != nil {too_large^ = true}
		return nil, .Invalid_Argument
	}
	previous := ""
	for file in files {
		if !bundle_name(file.name) || file.name <= previous {return nil, .Invalid_Argument}
		number, _ := strconv.write_int(digits[:], i64(len(file.data)), 10)
		header := len(number) + 2
		if header > limit-size || len(file.name) > limit-size-header {
			if too_large != nil {too_large^ = true}
			return nil, .Invalid_Argument
		}
		size += header + len(file.name)
		if len(file.data) > limit-size {
			if too_large != nil {too_large^ = true}
			return nil, .Invalid_Argument
		}
		size += len(file.data)
		previous = file.name
	}
	buf, err := make([]byte, size, allocator)
	if err != nil {return nil, err}
	at := copy(buf, BUNDLE_HEADER)
	count, _ = strconv.write_int(digits[:], i64(len(files)), 10)
	at += copy(buf[at:], count)
	at += copy(buf[at:], "\n")
	for file in files {
		number, _ := strconv.write_int(digits[:], i64(len(file.data)), 10)
		at += copy(buf[at:], number)
		at += copy(buf[at:], " ")
		at += copy(buf[at:], file.name)
		at += copy(buf[at:], "\n")
		at += copy(buf[at:], file.data)
	}
	return buf, nil
}

// lifetime: the file slice belongs to allocator, and its names and data borrow bytes.
bundle_decode :: proc(bytes: []byte, allocator: mem.Allocator) -> ([]Bundle_File, bool) {
	text := string(bytes)
	if !strings.has_prefix(text, BUNDLE_HEADER) {return nil, false}
	text = text[len(BUNDLE_HEADER):]
	count_text, count_end, after_count := strings.partition(text, "\n")
	text = after_count
	count, count_ok := bundle_number(count_text)
	if count_end == "" || !count_ok || count > u64(len(text)/len("0 runs/a.itf.json\n")) {return nil, false}
	files, err := make([]Bundle_File, int(count), allocator)
	if err != nil {return nil, false}
	accepted := false
	defer if !accepted {delete(files, allocator)}
	previous := ""
	for &file in files {
		line, line_end, payload := strings.partition(text, "\n")
		text = payload
		number, _, name := strings.partition(line, " ")
		size, size_ok := bundle_number(number)
		if line_end == "" || !size_ok || size > u64(len(text)) || !bundle_name(name) || name <= previous {
			return nil, false
		}
		file = {name, transmute([]byte)text[:int(size)]}
		text = text[int(size):]
		previous = name
	}
	if text != "" {return nil, false}
	accepted = true
	return files, true
}

Pack_Result :: enum {Failed, Too_Large, Done}

// lifetime: the caller owns and deletes the returned array, which is nil unless Done.
bundle_pack :: proc(bundle: []byte, limit: int, allocator: mem.Allocator) -> ([dynamic]byte, Pack_Result) {
	if limit <= 0 {return nil, .Failed}
	out: [dynamic]byte
	out.allocator = allocator
	err := deflate.compress_zlib_to_dynamic(&out, bundle, .Level_1, {max_output_size = limit}, allocator)
	if err != nil {
		delete(out)
		return nil, .Too_Large if err == compress.General_Error.Output_Too_Short else .Failed
	}
	return out, .Done
}

// lifetime: the caller owns and deletes the returned array, which is nil on failure.
bundle_unpack :: proc(packed: []byte, limit: int, allocator: mem.Allocator) -> ([dynamic]byte, bool) {
	if limit <= 0 || len(packed) == 0 {return nil, false}
	out: [dynamic]byte
	out.allocator = allocator
	if deflate.decompress_zlib_from_bytes(&out, packed, -1, {max_output_size = limit}, allocator) != nil {
		delete(out)
		return nil, false
	}
	return out, true
}
