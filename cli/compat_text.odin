package main

// Text rules of the former Python helpers: UTF-8 decoding with CPython's messages,
// repr, newline and whitespace rules and OSError text.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode/utf8"

// kind "" means no error. errno is 0 for errors that are not system errors.
Text_Error :: struct {
	kind:    string,
	message: string,
	errno:   int,
}

// Returns the length of the valid UTF-8 sequence at data[0], or, for an invalid one,
// the length of the maximal invalid part and CPython's reason.
utf8_step :: proc(data: []byte) -> (size: int, reason: string) {
	c := data[0]
	need: int
	lo, hi := u8(0x80), u8(0xBF)
	switch {
	case c < 0x80:
		return 1, ""
	case c >= 0xC2 && c <= 0xDF:
		need = 2
	case c >= 0xE0 && c <= 0xEF:
		need = 3
		if c == 0xE0 {lo = 0xA0}
		if c == 0xED {hi = 0x9F}
	case c >= 0xF0 && c <= 0xF4:
		need = 4
		if c == 0xF0 {lo = 0x90}
		if c == 0xF4 {hi = 0x8F}
	case:
		return 1, "invalid start byte"
	}
	for i in 1 ..< need {
		if i >= len(data) {return i, "unexpected end of data"}
		b := data[i]
		l, h := u8(0x80), u8(0xBF)
		if i == 1 {l, h = lo, hi}
		if b < l || b > h {return i, "invalid continuation byte"}
	}
	return need, ""
}

// Pure. Python's bytes.decode("utf-8").
decode_utf8_strict :: proc(data: []byte) -> (text: string, err: Text_Error) {
	i := 0
	for i < len(data) {
		size, reason := utf8_step(data[i:])
		if reason != "" {
			message: string
			if size == 1 {
				message = fmt.aprintf("'utf-8' codec can't decode byte 0x%02x in position %d: %s", data[i], i, reason)
			} else {
				message = fmt.aprintf("'utf-8' codec can't decode bytes in position %d-%d: %s", i, i + size - 1, reason)
			}
			return "", Text_Error{kind = "UnicodeDecodeError", message = message}
		}
		i += size
	}
	return string(data), {}
}

// Pure. Python's decode("utf-8", errors="replace").
decode_utf8_replace :: proc(data: []byte) -> string {
	b := strings.builder_make()
	i := 0
	for i < len(data) {
		size, reason := utf8_step(data[i:])
		if reason != "" {
			strings.write_string(&b, "\uFFFD")
		} else {
			strings.write_bytes(&b, data[i:i + size])
		}
		i += size
	}
	return strings.to_string(b)
}

// Pure. The newline translation of a Python text file: CRLF and CR become LF.
universal_newlines :: proc(text: string) -> string {
	if strings.index_byte(text, '\r') < 0 {return text}
	b := strings.builder_make()
	for i := 0; i < len(text); i += 1 {
		if text[i] == '\r' {
			strings.write_byte(&b, '\n')
			if i + 1 < len(text) && text[i + 1] == '\n' {i += 1}
		} else {
			strings.write_byte(&b, text[i])
		}
	}
	return strings.to_string(b)
}

// Surrogates are stored in their three byte form, which valid input cannot contain.
surrogate_at :: proc(text: string, i: int) -> (code: rune, ok: bool) {
	if i + 2 < len(text) && text[i] == 0xED && text[i + 1] >= 0xA0 && text[i + 1] <= 0xBF && text[i + 2] & 0xC0 == 0x80 {
		return rune(0xD000) | rune(text[i + 1] & 0x3F) << 6 | rune(text[i + 2] & 0x3F), true
	}
	return 0, false
}

has_surrogate :: proc(text: string) -> bool {
	for i in 0 ..< len(text) {
		if _, ok := surrogate_at(text, i); ok {return true}
	}
	return false
}

// Next code point: a stored surrogate, a valid scalar, or one undecodable byte
// (reported as the surrogate U+DCxx, as Python's surrogateescape does).
next_code :: proc(text: string, i: int) -> (code: rune, size: int) {
	if s, ok := surrogate_at(text, i); ok {return s, 3}
	r, n := utf8.decode_rune_in_string(text[i:])
	if r == utf8.RUNE_ERROR && n <= 1 {return rune(0xDC00) + rune(text[i]), 1}
	return r, n
}

is_printable_rune :: proc(r: rune) -> bool {
	lo, hi := 0, len(NONPRINTABLE_RANGES)
	for lo < hi {
		mid := (lo + hi) / 2
		if r < NONPRINTABLE_RANGES[mid][0] {
			hi = mid
		} else if r > NONPRINTABLE_RANGES[mid][1] {
			lo = mid + 1
		} else {
			return false
		}
	}
	return true
}

// Pure. Python's repr() of a str.
py_repr :: proc(text: string) -> string {
	quote := u8('\'')
	if strings.index_byte(text, '\'') >= 0 && strings.index_byte(text, '"') < 0 {quote = '"'}
	b := strings.builder_make()
	strings.write_byte(&b, quote)
	for i := 0; i < len(text); {
		r, n := next_code(text, i)
		switch {
		case r == rune(quote) || r == '\\':
			strings.write_byte(&b, '\\')
			strings.write_byte(&b, u8(r))
		case r == '\t':
			strings.write_string(&b, "\\t")
		case r == '\n':
			strings.write_string(&b, "\\n")
		case r == '\r':
			strings.write_string(&b, "\\r")
		case r < 0x20 || r == 0x7F:
			fmt.sbprintf(&b, "\\x%02x", int(r))
		case r < 0x7F:
			strings.write_byte(&b, u8(r))
		case is_printable_rune(r):
			strings.write_string(&b, text[i:i + n])
		case r <= 0xFF:
			fmt.sbprintf(&b, "\\x%02x", int(r))
		case r <= 0xFFFF:
			fmt.sbprintf(&b, "\\u%04x", int(r))
		case:
			fmt.sbprintf(&b, "\\U%08x", int(r))
		}
		i += n
	}
	strings.write_byte(&b, quote)
	return strings.to_string(b)
}

is_python_space :: proc(r: rune) -> bool {
	switch r {
	case 0x09 ..= 0x0D, 0x1C ..= 0x20, 0x85, 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
		return true
	}
	return false
}

// Pure. Python's str.strip(); the result borrows text.
strip_unicode :: proc(text: string) -> string {
	start := 0
	for start < len(text) {
		r, n := utf8.decode_rune_in_string(text[start:])
		if !is_python_space(r) {break}
		start += n
	}
	end := len(text)
	for end > start {
		r, n := utf8.decode_last_rune_in_string(text[start:end])
		if !is_python_space(r) {break}
		end -= n
	}
	return text[start:end]
}

errno_kind :: proc(errno: int) -> string {
	when ODIN_OS == .Windows {
		return "OSError"
	} else {
		#partial switch posix_errno(errno) {
		case .ENOENT:
			return "FileNotFoundError"
		case .EACCES, .EPERM:
			return "PermissionError"
		case .EEXIST:
			return "FileExistsError"
		case .ENOTDIR:
			return "NotADirectoryError"
		case .EISDIR:
			return "IsADirectoryError"
		}
		return "OSError"
	}
}

// Pure. str() of Python's OSError: "[Errno N] text: 'path'" with " -> 'second'".
os_error :: proc(errno: int, path: string, second := "") -> Text_Error {
	message: string
	if second != "" {
		message = fmt.aprintf("[Errno %d] %s: %s -> %s", errno, errno_text(errno), py_repr(path), py_repr(second))
	} else {
		message = fmt.aprintf("[Errno %d] %s: %s", errno, errno_text(errno), py_repr(path))
	}
	return Text_Error{kind = errno_kind(errno), message = message, errno = errno}
}

// The error number of a core:os error, 0 when it is not a system error.
errno_of :: proc(err: os.Error) -> int {
	#partial switch e in err {
	case os.Platform_Error:
		return int(e)
	case os.General_Error:
		when ODIN_OS != .Windows {
			#partial switch e {
			case .Not_Exist:
				return int(posix_errno_value(.ENOENT))
			case .Exist:
				return int(posix_errno_value(.EEXIST))
			}
		}
	}
	return 0
}

// Python's stderr writes what it cannot encode as \udXXX.
stderr_text :: proc(text: string) -> string {
	if utf8.valid_string(text) && !has_surrogate(text) {return text}
	b := strings.builder_make()
	for i := 0; i < len(text); {
		r, n := next_code(text, i)
		if r >= 0xD800 && r <= 0xDFFF {
			fmt.sbprintf(&b, "\\u%04x", int(r))
		} else {
			strings.write_string(&b, text[i:i + n])
		}
		i += n
	}
	return strings.to_string(b)
}

write_stderr :: proc(text: string) {
	os.write_string(os.stderr, stderr_text(text))
}

// N1: the last line of the former traceback.
report_uncaught :: proc(err: Text_Error) -> int {
	write_stderr(fmt.aprintf("%s: %s\n", err.kind, err.message))
	return EXIT_FAILURE
}

// Pure. The error of str.encode("utf-8") on text with a surrogate; kind "" when none.
encode_error :: proc(text: string) -> Text_Error {
	position := 0
	for i := 0; i < len(text); position += 1 {
		code, size := next_code(text, i)
		if _, stored := surrogate_at(text, i); stored {
			count := 1
			for j := i + size; j < len(text); j += 3 {
				if _, more := surrogate_at(text, j); !more {break}
				count += 1
			}
			message: string
			if count == 1 {
				message = fmt.aprintf("'utf-8' codec can't encode character '\\u%04x' in position %d: surrogates not allowed", int(code), position)
			} else {
				message = fmt.aprintf("'utf-8' codec can't encode characters in position %d-%d: surrogates not allowed", position, position + count - 1)
			}
			return Text_Error{kind = "UnicodeEncodeError", message = message}
		}
		i += size
	}
	return {}
}

// The command arena owns the returned hex text.
hex_text :: proc(bytes: []byte) -> string {
	text := strings.builder_make()
	for b in bytes {fmt.sbprintf(&text, "%02x", b)}
	return strings.to_string(text)
}
