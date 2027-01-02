package ir

import "core:odin/tokenizer"
import "core:os"
import "core:strings"

@(private)
Build_Target :: struct {
    os:   string,
    arch: string,
}

@(private)
Build_Choice :: enum { Refuse, Include, Skip }

@(private)
File_Visibility :: enum { Public, Package, File }

@(private)
Build_Selection :: struct {
    choice: Build_Choice,
    line:   int,
    reason: string,
    visibility: File_Visibility,
}

@(private = "file")
Build_Axis :: enum { Ordinary, OS, Arch, Unsupported }

@(private = "file")
build_axis :: proc(word: string) -> Build_Axis {
    switch word {
    case "darwin", "linux", "windows", "unix": return .OS
    case "amd64", "arm64": return .Arch
    }
    for suffix in BUILD_SUFFIXES {
        if suffix == word {
            return .Unsupported
        }
    }
    return .Ordinary
}

@(private = "file")
build_suffix :: proc(stem: string, target: Build_Target) -> Build_Selection {
    rest := stem
    after := Build_Axis.Ordinary
    matches := true
    for {
        i := strings.last_index_byte(rest, '_')
        if i < 0 {
            break
        }
        word := rest[i + 1:]
        axis := build_axis(word)
        if axis == .Ordinary {
            break
        }
        if axis == .Unsupported || (after != .Ordinary && !(axis == .OS && after == .Arch)) {
            return {.Refuse, 1, "unsupported or ambiguous build suffix", .Public}
        }
        if word == "unix" {
            if target.os != "darwin" && target.os != "linux" {
                return {.Refuse, 1, "'_unix' suffix has unverified compiler parity on this target", .Public}
            }
        } else {
            matches = matches && word == (target.os if axis == .OS else target.arch)
        }
        after = axis
        rest = rest[:i]
    }
    return {(.Include if matches else .Skip), 1, "", .Public}
}

@(private = "file")
build_alternatives :: proc(rest: string, target: Build_Target, line: int) -> Build_Selection {
    rest := rest
    matches := false
    for {
        term, more, comma := split_component(rest, ',')
        term = strings.trim(term, " \t\r")
        negate := strings.has_prefix(term, "!")
        if negate {
            term = term[1:]
        }
        axis := build_axis(term)
        if (axis != .OS && axis != .Arch) || term == "unix" {
            return {.Refuse, line, "unsupported or malformed '#+build' alternative", .Public}
        }
        matches = matches || ((term == (target.os if axis == .OS else target.arch)) != negate)
        if !comma {
            break
        }
        rest = more
    }
    return {(.Include if matches else .Skip), line, "", .Public}
}

@(private = "file")
header_space :: proc(b: byte) -> bool {
    return b == ' ' || b == '\t' || b == '\r' || b == '\n'
}

@(private)
select_build_file :: proc(f: Source_File, target: Build_Target, suffixes: bool) -> Build_Selection {
    suffix := Build_Selection{.Include, 1, "", .Public}
    if suffixes {
        _, base := os.split_path(f.name)
        suffix = build_suffix(strings.trim_suffix(base, ".odin"), target)
        if suffix.choice == .Refuse {
            return suffix
        }
    }
    src := strings.trim_prefix(f.src, "\xef\xbb\xbf")
    line, comment_depth := 1, 0
    saw_package := false
    selection := Build_Selection{.Include, 0, "", .Public}
    ignored := false
    i := 0
    for i < len(src) {
        tail := src[i:]
        if strings.has_prefix(tail, "/*") {
            comment_depth += 1
            i += 2
        } else if comment_depth > 0 {
            if strings.has_prefix(tail, "*/") {
                comment_depth -= 1
                i += 2
            } else {
                line += int(src[i] == '\n')
                i += 1
            }
        } else if header_space(src[i]) {
            line += int(src[i] == '\n')
            i += 1
        } else if strings.has_prefix(tail, "//") {
            nl := strings.index_byte(tail, '\n')
            i += len(tail) if nl < 0 else nl
        } else if saw_package {
            if valid_header_name(tail) {
                break
            }
            break
        } else if strings.has_prefix(tail, "#+") {
            header, _, _ := split_component(tail, '\n')
            // Comments are lexed by the outer scanner, including nested or
            // multiline block comments that begin after the build terms.
            for marker in ([]string{"//", "/*"}) {
                if start := strings.index(header, marker); start >= 0 {
                    header = header[:start]
                }
            }
            text := strings.trim_space(header)
            switch {
            case text == "#+feature using-stmt", directive_token(text, "#+vet"):
            case text == "#+ignore":
                ignored = true
                selection.choice, selection.line = .Skip, line
            case text == "#+private file" || text == "#+private package":
                if selection.visibility != .Public {
                    return {.Refuse, line, "repeated '#+private' directive", .Public}
                }
                selection.visibility = .File if strings.has_suffix(text, "file") else .Package
            case directive_token(text, "#+build") && len(text) > len("#+build"):
                predicate := build_alternatives(text[len("#+build"):], target, line)
                if predicate.choice == .Refuse do return predicate
                if selection.choice != .Skip {
                    selection.choice, selection.line = predicate.choice, line
                }
            case:
                return {.Refuse, line, "unsupported or malformed file directive", .Public}
            }
            i += len(header)
        } else if strings.has_prefix(tail, "package") && len(tail) > len("package") &&
                  (header_space(tail[len("package")]) || strings.has_prefix(tail[len("package"):], "/")) {
            saw_package = true
            i += len("package")
        } else {
            break
        }
    }
    if ignored do return selection
    if !saw_package || !valid_header_name(src[i:]) {
        return {.Refuse, line, "malformed package header", .Public}
    }
    if suffix.choice == .Skip {
        selection.choice, selection.line = suffix.choice, suffix.line
    }
    return selection
}

@(private = "file")
directive_token :: proc(text, token: string) -> bool {
    return text == token || (len(text) > len(token) && strings.has_prefix(text, token) && header_space(text[len(token)]))
}

@(private = "file")
valid_header_name :: proc(tail: string) -> bool {
    end := len(tail)
    for r, i in tail {
        if !tokenizer.is_letter(r) && !(i > 0 && tokenizer.is_digit(r)) {
            end = i
            break
        }
    }
    name := tail[:end]
    if name == "" || name == "_" {
        return false
    }
    for kind in (tokenizer.Token_Kind.B_Keyword_Begin + tokenizer.Token_Kind(1)) ..< tokenizer.Token_Kind.B_Keyword_End {
        if name == tokenizer.tokens[kind] {
            return false
        }
    }
    return end == len(tail) || header_space(tail[end]) || tail[end] == ';' ||
           strings.has_prefix(tail[end:], "//") || strings.has_prefix(tail[end:], "/*")
}

@(private)
include_source :: proc(c: ^Ctx, f: Source_File, suffixes: bool) -> Build_Selection {
    if !c.advanced {
        if reason := build_selection_reason(f); reason != "" {
            diag(c, .E_UNSUPPORTED_SYNTAX, Source_Span{intern(c, f.name), 1, 1, 1, 1}, "%s", reason)
            return {.Refuse, 1, reason, .Public}
        }
        return {.Include, 0, "", .Public}
    }
    selected := select_build_file(f, c.target, suffixes)
    if selected.choice == .Refuse {
        diag(c, .E_UNSUPPORTED_SYNTAX,
            Source_Span{intern(c, f.name), selected.line, 1, selected.line, 1}, "%s", selected.reason)
    }
    return selected
}

// A file that Odin omits by name does not need to be opened to check its type.
@(private)
build_suffix_for_unreadable :: proc(name: string, target: Build_Target) -> bool {
    return build_suffix(strings.trim_suffix(name, ".odin"), target).choice == .Skip
}

@(private)
split_component :: proc(s: string, separator: byte) -> (head, tail: string, found: bool) {
    i := strings.index_byte(s, separator)
    if i < 0 {
        return s, "", false
    }
    return s[:i], s[i + 1:], true
}
