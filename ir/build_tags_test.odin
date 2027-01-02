package ir

import "core:testing"

@(test)
test_advanced_build_selection :: proc(t: ^testing.T) {
    Darwin :: Build_Target{"darwin", "arm64"}
    Linux :: Build_Target{"linux", "amd64"}
    Windows :: Build_Target{"windows", "amd64"}
    Basic :: "package source\n"

    cases := []struct {
        target:   Build_Target,
        filename: string,
        header:   string,
        choice:   Build_Choice,
        line:     int,
    } {
        {Darwin, "ordinary_words.odin", Basic, .Include, 0},
        {Darwin, "a_darwin.odin", Basic, .Include, 0},
        {Darwin, "a_linux.odin", Basic, .Skip, 1},
        {Darwin, "a_arm64.odin", Basic, .Include, 0},
        {Darwin, "a_amd64.odin", Basic, .Skip, 1},
        {Darwin, "a_darwin_arm64.odin", Basic, .Include, 0},
        {Darwin, "a_linux_arm64.odin", Basic, .Skip, 1},
        {Linux, "a_linux_amd64.odin", Basic, .Include, 0},
        {Windows, "a_windows_amd64.odin", Basic, .Include, 0},
        {Windows, "a_linux.odin", "#+build windows\npackage source\n", .Skip, 1},
        {Darwin, "a_darwin.odin", "#+build windows\npackage source\n", .Skip, 1},
        {Darwin, "a_unix.odin", Basic, .Include, 0},
        {Linux, "a_unix.odin", Basic, .Include, 0},
        {Windows, "a_unix.odin", Basic, .Refuse, 1},
        {Darwin, "a_darwin_linux.odin", Basic, .Refuse, 1},
        {Darwin, "a_arm64_darwin.odin", Basic, .Refuse, 1},
        {Darwin, "a_amd64_arm64.odin", Basic, .Refuse, 1},
        {Darwin, "a_freebsd.odin", Basic, .Refuse, 1},
        {Darwin, "a_linux_wasm32.odin", Basic, .Refuse, 1},
        {Darwin, "a.odin", "\xef\xbb\xbf/* /* package fake */ done */\r\n#+build amd64, arm64\r\npackage source\r\n", .Include, 2},
        {Darwin, "a.odin", "#+build linux /* nested /* note */ */\npackage // note\nsource\n", .Skip, 1},
        {Darwin, "a.odin", "#+build linux\npackage\n", .Refuse, 3},
        {Darwin, "a.odin", "#+build linux\npackage ?\n", .Refuse, 2},
        {Windows, "a.odin", "#+build !windows\npackage source\n", .Skip, 1},
        {Linux, "a.odin", "// #+build invalid\n#+build !windows\npackage source\n", .Include, 2},
        {Darwin, "a.odin", "#+build darwin, false_tag\npackage source\n", .Refuse, 1},
        {Darwin, "a.odin", "#+build darwin\n#+build arm64\npackage source\n", .Refuse, 2},
        {Darwin, "a.odin", "#+build darwin,,arm64\npackage source\n", .Refuse, 1},
        {Darwin, "a.odin", "#+build\npackage source\n", .Refuse, 1},
        {Darwin, "a.odin", "#+build arm64 darwin\npackage source\n", .Refuse, 1},
        {Darwin, "a.odin", "#+build unix\npackage source\n", .Refuse, 1},
        {Darwin, "a.odin", "/* package fake\n", .Refuse, 2},
        {Darwin, "a.odin", "#+ignore\npackage source\n", .Refuse, 1},
    }
    for item in cases {
        selected := select_build_file({item.filename, item.header}, item.target, true)
        testing.expectf(t, selected.choice == item.choice && selected.line == item.line,
            "%v %s selected %v on line %d, expected %v on line %d",
            item.target, item.filename, selected.choice, selected.line, item.choice, item.line)
    }
    testing.expect_value(t, select_build_file({"a_linux.odin", Basic}, Darwin, false).choice, Build_Choice.Include)
    testing.expect_value(t, select_build_file({"a_linux.odin", "#+build windows\npackage source\n"}, Darwin, false).choice, Build_Choice.Skip)
}
