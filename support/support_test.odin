#+test
#+build !windows
package support

// U1 to U8 of docs/migration/raven-init.md. Run from the repository root: the tests make their
// directories below .raven. Expected values are literals, never output of the code under test.

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"

@(private = "file")
Fixture :: struct {
	arena: virtual.Arena,
	root:  string,
}

@(private = "file")
setup :: proc(t: ^testing.T, f: ^Fixture) -> mem.Allocator {
	testing.expect(t, virtual.arena_init_growing(&f.arena) == nil)
	a := virtual.arena_allocator(&f.arena)
	root, err := os.make_directory_temp(".raven", "support-test.", a)
	testing.expect(t, err == nil, "run from the repository root with .raven present")
	f.root = root
	return a
}

@(private = "file")
teardown :: proc(f: ^Fixture) {
	os.remove_all(f.root)
	virtual.arena_destroy(&f.arena)
}

@(private = "file")
dir_of :: proc(a: mem.Allocator, parts: ..string) -> string {
	out, _ := strings.join(parts, "/", a)
	return out
}

// Release v ships a.odin, and b.odin for 1 and 2.
@(private = "file")
release :: proc(a: mem.Allocator, v: int) -> []File {
	list := make([dynamic]File, a)
	av := fmt.aprintf("a%d\n", v, allocator = a)
	append(&list, File{"a.odin", transmute([]byte)av})
	if v < 3 {
		bv := fmt.aprintf("b%d\n", v, allocator = a)
		append(&list, File{"b.odin", transmute([]byte)bv})
	}
	return list[:]
}

@(private = "file")
text_of :: proc(a: mem.Allocator, path: string) -> string {
	data, err := os.read_entire_file(path, a)
	return string(data) if err == nil else "<absent>"
}

@(private = "file")
put :: proc(t: ^testing.T, path, text: string) {
	testing.expect(t, os.write_entire_file(path, transmute([]byte)text) == nil)
}

// Plans and applies every step; refusals fail the test.
@(private = "file")
install :: proc(t: ^testing.T, a: mem.Allocator, dir: string, v: int, limit := max(int)) {
	plan, err := plan_directory(dir, release(a, v), a)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(plan.refusals), 0)
	for step, i in plan.steps {
		if i >= limit {break}
		code, _ := apply_step(dir, step)
		testing.expect_value(t, code, Error.None)
	}
}

@(private = "file")
expect_release :: proc(t: ^testing.T, a: mem.Allocator, dir: string, v: int) {
	testing.expect_value(t, text_of(a, dir_of(a, dir, "a.odin")), fmt.aprintf("a%d\n", v, allocator = a))
	want_b := fmt.aprintf("b%d\n", v, allocator = a) if v < 3 else "<absent>"
	testing.expect_value(t, text_of(a, dir_of(a, dir, "b.odin")), want_b)
}

@(test)
test_u1_decide :: proc(t: ^testing.T) {
	x, y, z: Hash
	x[0], y[0], z[0] = 1, 2, 3
	absent := Seen{kind = .Absent}
	old := Seen{.Regular, x}
	other := Seen{kind = .Other}
	testing.expect_value(t, decide(absent, y, nil), Verdict.Create)
	testing.expect_value(t, decide(absent, y, []Hash{x}), Verdict.Create)
	testing.expect_value(t, decide(absent, nil, []Hash{x}), Verdict.Keep)
	testing.expect_value(t, decide(old, x, nil), Verdict.Keep)
	testing.expect_value(t, decide(old, x, []Hash{y}), Verdict.Keep)
	testing.expect_value(t, decide(old, y, []Hash{z, x}), Verdict.Update)
	testing.expect_value(t, decide(old, nil, []Hash{x}), Verdict.Remove)
	testing.expect_value(t, decide(old, y, nil), Verdict.Refuse)
	testing.expect_value(t, decide(old, y, []Hash{y}), Verdict.Refuse)
	testing.expect_value(t, decide(old, nil, nil), Verdict.Refuse)
	testing.expect_value(t, decide(other, y, []Hash{y}), Verdict.Refuse)
	testing.expect_value(t, decide(other, nil, nil), Verdict.Refuse)
}

@(test)
test_u2_manifest :: proc(t: ^testing.T) {
	f: Fixture
	a := setup(t, &f)
	defer teardown(&f)
	h1 := hash_bytes(transmute([]byte)string("abc"))
	entries := []Entry{{"b.odin", h1}, {"a.odin", h1}, {"a.odin", h1}}
	text, err := manifest_text(true, entries, a)
	testing.expect_value(t, err, Error.None)
	digest := "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
	want := strings.concatenate({"raven-support 1\nstate writing\n", digest, " a.odin\n", digest, " b.odin\n"}, a)
	testing.expect_value(t, string(text), want)
	parsed, ok, _ := parse_manifest(string(text), a)
	testing.expect(t, ok && parsed.writing && len(parsed.entries) == 2)
	testing.expect_value(t, parsed.entries[0].name, "a.odin")
	testing.expect(t, parsed.entries[1].hash == h1)

	line :: proc(a: mem.Allocator, digest, name: string) -> string {
		out, _ := strings.concatenate({"raven-support 1\nstate ready\n", digest, " ", name, "\n"}, a)
		return out
	}
	big := strings.repeat("x", 64 * 1024 + 1, a)
	bad := []string {
		"raven-support 2\nstate ready\n",
		"raven-support 1\nstate done\n",
		line(a, strings.to_upper(digest, a), "a.odin"),
		line(a, digest[:63], "a.odin"),
		"raven-support 1\nstate ready\nabc\n",
		"raven-support 1\nstate ready",
		line(a, digest, "../x"),
		line(a, digest, "a/b"),
		line(a, digest, ".raven-support"),
		line(a, digest, ".."),
		big,
	}
	for text, i in bad {
		_, good, parse_err := parse_manifest(text, a)
		testing.expectf(t, !good && parse_err == .None, "bad manifest %d accepted", i)
	}
}

@(test)
test_u3_every_crash :: proc(t: ^testing.T) {
	f: Fixture
	a := setup(t, &f)
	defer teardown(&f)
	serial := 0
	for i in 0 ..= 3 {
		for j in 1 ..= 3 {
			total := 8
			for k in 0 ..= total {
				for l in 1 ..= 3 {
					serial += 1
					dir := fmt.aprintf("%s/u3-%d", f.root, serial, allocator = a)
					if i > 0 {install(t, a, dir, i)}
					install(t, a, dir, j, k)
					install(t, a, dir, l)
					expect_release(t, a, dir, l)
					plan, _ := plan_directory(dir, release(a, l), a)
					testing.expectf(t, len(plan.steps) == 0 && len(plan.refusals) == 0, "not converged i=%d j=%d k=%d l=%d", i, j, k, l)
					os.remove_all(dir)
				}
			}
		}
	}
}

@(test)
test_u4_user_content :: proc(t: ^testing.T) {
	f: Fixture
	a := setup(t, &f)
	defer teardown(&f)
	refused :: proc(t: ^testing.T, a: mem.Allocator, dir: string, v: int, name: string) {
		plan, err := plan_directory(dir, release(a, v), a)
		testing.expect_value(t, err, Error.None)
		testing.expectf(t, len(plan.refusals) == 1 && len(plan.steps) == 0 && plan.refusals[0].name == name, "no refusal of %s", name)
	}
	// Edited before the run: every file, also one that release 3 would remove.
	for name, i in ([]string{"a.odin", "b.odin"}) {
		for v in ([]int{2, 3}) {
			dir := fmt.aprintf("%s/before-%d-%d", f.root, i, v, allocator = a)
			install(t, a, dir, 1)
			put(t, dir_of(a, dir, name), "user\n")
			refused(t, a, dir, v, name)
			testing.expect_value(t, text_of(a, dir_of(a, dir, name)), "user\n")
		}
	}
	// A foreign *.odin joins the package.
	dir := dir_of(a, f.root, "foreign")
	install(t, a, dir, 1)
	put(t, dir_of(a, dir, "z.odin"), "user\n")
	refused(t, a, dir, 1, "z.odin")
	// Edited during a run: after the intent, before the step that changes the file.
	for name, i in ([]string{"a.odin", "b.odin"}) {
		for v in ([]int{2, 3}) {
			during := fmt.aprintf("%s/during-%d-%d", f.root, i, v, allocator = a)
			install(t, a, during, 1)
			plan, _ := plan_directory(during, release(a, v), a)
			code, _ := apply_step(during, plan.steps[0])
			testing.expect_value(t, code, Error.None)
			put(t, dir_of(a, during, name), "user\n")
			changed := false
			for step in plan.steps[1:] {
				if step.kind == .Record_Final {break}
				result, _ := apply_step(during, step)
				if result != .None {
					testing.expect_value(t, result, Error.Changed)
					changed = true
					break
				}
			}
			testing.expect(t, changed)
			testing.expect_value(t, text_of(a, dir_of(a, during, name)), "user\n")
		}
	}
}

@(test)
test_u5_not_a_file :: proc(t: ^testing.T) {
	f: Fixture
	a := setup(t, &f)
	defer teardown(&f)
	for kind in 0 ..< 3 {
		dir := fmt.aprintf("%s/u5-%d", f.root, kind, allocator = a)
		install(t, a, dir, 1)
		path := dir_of(a, dir, "a.odin")
		testing.expect(t, os.remove(path) == nil)
		switch kind {
		case 0:
			testing.expect(t, posix.mkfifo(strings.clone_to_cstring(path, a), {.IRUSR, .IWUSR}) == .OK)
		case 1:
			testing.expect(t, os.symlink("b.odin", path) == nil)
		case 2:
			testing.expect(t, os.make_directory(path) == nil)
		}
		plan, err := plan_directory(dir, release(a, 2), a)
		testing.expect_value(t, err, Error.None)
		testing.expectf(t, len(plan.refusals) == 1 && len(plan.steps) == 0, "case %d not refused", kind)
	}
}

@(private = "file")
Failing :: struct {
	backing:  mem.Allocator,
	fail_at:  int,
	count:    int,
}

@(private = "file")
failing_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^Failing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.count == f.fail_at {return nil, .Out_Of_Memory}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
test_u6_allocation_failure :: proc(t: ^testing.T) {
	f: Fixture
	a := setup(t, &f)
	defer teardown(&f)
	dir := dir_of(a, f.root, "u6")
	install(t, a, dir, 1)
	files := release(a, 3)
	reference, ref_err := plan_directory(dir, files, a)
	testing.expect_value(t, ref_err, Error.None)
	testing.expect(t, len(reference.steps) > 0)
	succeeded := false
	for at in 1 ..= 500 {
		scratch: virtual.Arena
		testing.expect(t, virtual.arena_init_growing(&scratch) == nil)
		failing := Failing{virtual.arena_allocator(&scratch), at, 0}
		plan, err := plan_directory(dir, files, mem.Allocator{failing_proc, &failing})
		if failing.count < at {
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, len(plan.steps), len(reference.steps))
			succeeded = true
		} else {
			testing.expectf(t, err == .Out_Of_Memory && len(plan.steps) == 0 && len(plan.refusals) == 0, "allocation %d: %v with %d steps", at, err, len(plan.steps))
		}
		virtual.arena_destroy(&scratch)
		if succeeded {break}
	}
	testing.expect(t, succeeded)
}

@(test)
test_u7_publish_tree :: proc(t: ^testing.T) {
	f: Fixture
	a := setup(t, &f)
	defer teardown(&f)
	parent := dir_of(a, f.root, "support")
	files := []File{{"ir/a.odin", transmute([]byte)string("package ir\n")}, {"lean-odin/runtime.c", transmute([]byte)string("int x;\n")}}
	dir, bad, err := publish_tree(parent, files, a)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(dir), len(parent) + 17)
	testing.expect_value(t, text_of(a, dir_of(a, dir, "ir/a.odin")), "package ir\n")
	again, _, again_err := publish_tree(parent, files, a)
	testing.expect(t, again_err == .None && again == dir)
	entries, _ := os.read_directory_by_path(parent, -1, a)
	testing.expect_value(t, len(entries), 1)

	// A file that is not a source is ignored.
	put(t, dir_of(a, dir, "note.txt"), "x")
	_, _, err = publish_tree(parent, files, a)
	testing.expect_value(t, err, Error.None)
	put(t, dir_of(a, dir, "ir/a.odin"), "edited\n")
	_, bad, err = publish_tree(parent, files, a)
	testing.expect(t, err == .Changed && bad == "ir/a.odin")
	testing.expect_value(t, text_of(a, dir_of(a, dir, "ir/a.odin")), "edited\n")
	testing.expect(t, os.remove(dir_of(a, dir, "ir/a.odin")) == nil)
	_, bad, err = publish_tree(parent, files, a)
	testing.expect(t, err == .Changed && bad == "ir/a.odin")
	put(t, dir_of(a, dir, "ir/a.odin"), "package ir\n")
	put(t, dir_of(a, dir, "ir/extra.odin"), "package ir\n")
	_, bad, err = publish_tree(parent, files, a)
	testing.expect(t, err == .Changed && bad == "ir/extra.odin")
}

@(test)
test_u8_sha256 :: proc(t: ^testing.T) {
	digest :: proc(t: ^testing.T, text, want: string) {
		h := hash_bytes(transmute([]byte)text)
		digits := "0123456789abcdef"
		buf: [64]byte
		for b, i in h {
			buf[2 * i], buf[2 * i + 1] = digits[b >> 4], digits[b & 15]
		}
		testing.expect_value(t, string(buf[:]), want)
	}
	digest(t, "", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
	digest(t, "abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
}

// Every refused allocation of a publication is reported and leaves neither the final directory
// nor a temporary one.
@(test)
test_u9_publish_allocation_failure :: proc(t: ^testing.T) {
	f: Fixture
	a := setup(t, &f)
	defer teardown(&f)
	parent := dir_of(a, f.root, "u9")
	files := []File{{"ir/a.odin", transmute([]byte)string("package ir\n")}, {"lean-odin/runtime.c", transmute([]byte)string("int x;\n")}}
	name := tree_name(files)
	final := dir_of(a, parent, string(name[:]))
	succeeded := false
	for at in 1 ..= 500 {
		// lifetime: scratch owns every allocation of this attempt; failing lives in this iteration.
		scratch: virtual.Arena
		testing.expect(t, virtual.arena_init_growing(&scratch) == nil)
		failing := Failing{virtual.arena_allocator(&scratch), at, 0}
		keep := context.allocator
		context.allocator = mem.Allocator{failing_proc, &failing}
		_, _, err := publish_tree(parent, files, context.allocator)
		context.allocator = keep
		virtual.arena_destroy(&scratch)
		if failing.count < at {
			testing.expect_value(t, err, Error.None)
			succeeded = true
			break
		}
		testing.expectf(t, err == .Out_Of_Memory, "allocation %d: %v", at, err)
		testing.expectf(t, !os.exists(final), "allocation %d left the tree", at)
		entries, _ := os.read_directory_by_path(parent, -1, a)
		testing.expectf(t, len(entries) == 0, "allocation %d left %v", at, entries[0].name if len(entries) > 0 else "")
	}
	testing.expect(t, succeeded)
}

@(test)
test_hex_into :: proc(t: ^testing.T) {
	out: [8]byte
	hex_into(out[:], {0x00, 0x0f, 0xa0, 0xff})
	testing.expect_value(t, string(out[:]), "000fa0ff")
}
