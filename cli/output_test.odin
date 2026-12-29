package main

import "core:os"
import "core:strings"
import "core:testing"

@(test)
test_windows_paths :: proc(t: ^testing.T) {
	testing.expect_value(t, path_join(`C:\Users\u`, ".builds/raven", true), "C:/Users/u/.builds/raven")
	testing.expect_value(t, path_parent("C:/x", true), "C:/")
	testing.expect_value(t, path_parent("C:/", true), "C:/")
	testing.expect(t, path_is_absolute("C:/x", true))
	testing.expect(t, !path_is_absolute("x", true) && !path_is_absolute("C:x", true))
	testing.expect_value(t, py_path(`\\?\C:\x`, true), "C:/x")
	testing.expect_value(t, path_join(`C:\`, "x", true), "C:/x")
	testing.expect_value(t, path_join(`C:\Users\u`, ".builds/raven", false), `C:\Users\u/.builds/raven`)
	testing.expect_value(t, path_parent("C:/x", false), "C:")
	testing.expect_value(t, path_parent("C:/", false), "C:")
	testing.expect(t, !path_is_absolute("C:/x", false))
	testing.expect_value(t, py_path(`\\?\C:\x`, false), `\\?\C:\x`)
	testing.expect_value(t, path_join(`C:\`, "x", false), `C:\/x`)
}

@(test)
test_windows_realpath :: proc(t: ^testing.T) {
	cases := [?][3]string{
		{`C:\Users\u`, `D:\w`, "C:/Users/u"},
		{`C:\Users\..\..\x`, `D:\w`, "C:/x"},
		{`C:\`, `D:\w`, "C:/"},
		{`..\..\..`, `C:\a\b`, "C:/"},
		{`x\y`, `C:\`, "C:/x/y"},
		{"x", `C:\a b`, "C:/a b/x"},
		{".", `\\?\C:\a`, "C:/a"},
		{`\x`, `D:\w\z`, "D:/x"},
		{`\\?\C:\x`, `D:\w`, "C:/x"},
		{"C:x", `C:\w`, ""},
		{"C:", `C:\w`, ""},
		{`\\server\share\x`, `C:\w`, ""},
		{`\\?\UNC\server\share`, `C:\w`, ""},
		{"x", `\\server\share`, ""},
	}
	for c in cases {
		path, rest, ok := path_start(native_path(c[0], true), native_path(c[1], true), true)
		testing.expect_value(t, ok, c[2] != "")
		if ok {
			for name in strings.split(rest, "/") {path = path_step(path, name, true)}
			testing.expect_value(t, path, c[2])
		}
	}
	x: Attempt
	got, ok := realpath(&x, `C:\absent\..\other\x`, false, true)
	testing.expect(t, ok)
	testing.expect_value(t, got, "C:/other/x")
	for path in ([]string{`\\server\share`, "C:x"}) {
		x = {}
		_, valid := realpath(&x, path, false, true)
		testing.expect(t, !valid)
		testing.expect_value(t, x.err.kind, "ValueError")
	}
	x = {}
	got, ok = realpath(&x, "//x/../y", false, false)
	testing.expect(t, ok)
	testing.expect_value(t, got, "/y")
}

@(test)
test_same_file_without_identity :: proc(t: ^testing.T) {
	empty := Entry_Stat{kind = .Directory}
	first := Entry_Stat{kind = .Directory, inode = 1, dev = 1}
	second := Entry_Stat{kind = .Directory, inode = 1, dev = 2}
	_, known := same_identity(empty, empty)
	testing.expect(t, !known)
	_, known = same_identity(empty, first)
	testing.expect(t, !known)
	same, known_first := same_identity(first, first)
	testing.expect(t, same && known_first)
	same, known = same_identity(first, second)
	testing.expect(t, !same && known)
}

@(test)
test_states_link :: proc(t: ^testing.T) {
	for text in ([]string{".raven", "/.raven/  \r\n", "other\n**/.raven\t\n", ".raven/"}) {
		testing.expect(t, states_link(text), text)
	}
	for text in ([]string{"", "#.raven", "!.raven", ".ravenous", " .raven", "sub/.raven", "**//.raven"}) {
		testing.expect(t, !states_link(text), text)
	}
}

when ODIN_OS != .Windows {
	@(test)
	test_output_layouts :: proc(t: ^testing.T) {
		project, err := os.make_directory_temp("", "raven output layouts ", context.allocator)
		if !testing.expect(t, err == nil) {return}
		defer os.remove_all(project)
		x: Attempt
		project, _ = resolve_path(&x, project, true)
		root := path_join(project, "build root")
		local := path_join(project, ".raven")
		target, _ := checkout_dir(&x, project, root)
		out, ok := check_output(&x, project, root)
		testing.expect(t, ok && !out.linked)
		testing.expect_value(t, out.dir, target)
		testing.expect(t, !path_lexists(local) && !path_lexists(target))
		testing.expect_value(t, os.make_directory_all(target), nil)
		testing.expect_value(t, os.symlink(target, local), nil)
		out, ok = check_output(&x, project, root)
		testing.expect(t, ok && out.linked)
		testing.expect_value(t, out.dir, target)
		testing.expect_value(t, os.remove(local), nil)
		testing.expect_value(t, os.make_directory(local), nil)
		x = {}
		_, ok = check_output(&x, project, root)
		testing.expect(t, !ok && strings.contains(x.err.message, "conflicts"))
		x = {}
		out, ok = find_output(&x, project)
		testing.expect(t, ok && out.linked)
		testing.expect_value(t, out.dir, local)
		testing.expect_value(t, os.remove(local), nil)
		testing.expect_value(t, os.symlink(path_join(project, "missing"), local), nil)
		x = {}
		_, ok = check_output(&x, project, root)
		testing.expect(t, !ok && strings.contains(x.err.message, "conflicts"))
	}

	@(test)
	test_output_directory_replaced :: proc(t: ^testing.T) {
		base, err := os.make_directory_temp("", "raven output replaced ", context.allocator)
		if !testing.expect(t, err == nil) {return}
		defer os.remove_all(base)
		path := path_join(base, "destination")
		fs := system_fs_ops()
		fs.mkdir = proc(_: rawptr, path: string) -> Text_Error {
			return os_error(17, path)
		}
		testing.expect_value(t, os.symlink(base, path), nil)
		x: Attempt
		testing.expect(t, !create_output(&x, fs, Output{dir = path}))
		testing.expect(t, strings.contains(x.err.message, "expected a real directory"))
		testing.expect_value(t, os.remove(path), nil)
		testing.expect_value(t, os.write_entire_file(path, "file"), nil)
		x = {}
		testing.expect(t, !create_output(&x, fs, Output{dir = path}))
		testing.expect(t, strings.contains(x.err.message, "expected a real directory"))
	}

	@(test)
	test_unlink_second_failure :: proc(t: ^testing.T) {
		project, err := os.make_directory_temp("", "raven unlink fault ", context.allocator)
		if !testing.expect(t, err == nil) {return}
		defer os.remove_all(project)
		root := path_join(project, "build root")
		fs := system_fs_ops()
		x: Attempt
		if !testing.expect(t, prepare_paths(&x, fs, project, false, root), x.err.message) {return}
		fs.unlink = proc(_: rawptr, path: string) -> Text_Error {
			if path_name(path) == ".raven" {return os_error(errno_value_denied(), path)}
			return remove_file(path)
		}
		removed, ok := unlink_slots(&x, fs, project, root)
		testing.expect(t, !ok && len(removed) == 1, x.err.message)
		testing.expect(t, !path_lexists(path_join(project, "_apalache-out")))
		identity: Attempt
		expected, resolved := checkout_dir(&identity, project, root)
		testing.expect(t, resolved)
		same, known := same_file(&identity, path_join(project, ".raven"), expected)
		testing.expect(t, same && known, identity.err.message)
	}
}
