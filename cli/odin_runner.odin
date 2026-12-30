package main

import "core:mem"
import "core:strings"

// Exact texts in the pinned core/testing/runner.odin. Keep source line numbers.
RUNNER_PATCH :: [?]struct {old, replacement: string}{
	{"\ttest_names: string,\n}", "\ttest_names: string, threads: int, seed: u64, has_seed: bool,\n}"},
	{"\t\t} else if arg == \"-help\" {", "\t\t} else if strings.starts_with(arg, \"-threads:\") { n, ok := strconv.parse_int(arg[9:], 10); if !ok || n < 1 {fmt.wprintfln(stderr, \"Invalid value in '%v'\", arg); os.exit(2)}; opts.threads = n } else if strings.starts_with(arg, \"-seed:\") { n, ok := strconv.parse_u64(arg[6:], 10); if !ok {fmt.wprintfln(stderr, \"Invalid value in '%v'\", arg); os.exit(2)}; opts.seed, opts.has_seed = n, true\t\t} else if arg == \"-help\" {"},
	{"@(require) import \"core:strings\"", "@(require) import \"core:strings\"; import \"core:strconv\""},
	{"\t\tfor selector in strings.split_iterator(&index_list, \",\") {", "\t\tmissing := false; defer if missing {os.exit(1)}; for selector in strings.split_iterator(&index_list, \",\") {"},
	{"\t\t\tif !found {", "\t\t\tif !found { missing = true"},
	{"\tthread_count = min(thread_count, total_test_count)", "\tif opts.threads > 0 {thread_count = opts.threads}; thread_count = min(thread_count, total_test_count)"},
	{"\t\tshared_random_seed := cast(u64)intrinsics.read_cycle_counter()", "\t\tshared_random_seed := opts.seed if opts.has_seed else cast(u64)intrinsics.read_cycle_counter()"},
}

// The result is owned by allocator. An incompatible runner returns empty text and no error.
patch_runner :: proc(source: string, allocator: mem.Allocator) -> (text: string, ok: bool, err: mem.Allocator_Error) {
	for pair in RUNNER_PATCH {
		if strings.count(source, pair.old) != 1 ||
		   strings.count(pair.old, "\n") != strings.count(pair.replacement, "\n") {return "", false, nil}
	}
	text_owned, clone_err := strings.clone(source, allocator)
	if clone_err != nil {return "", false, clone_err}
	for pair in RUNNER_PATCH {
		start := strings.index(text_owned, pair.old)
		if start < 0 {delete(text_owned, allocator); return "", false, nil}
		next, replace_err := strings.concatenate({text_owned[:start], pair.replacement, text_owned[start+len(pair.old):]}, allocator)
		delete(text_owned, allocator)
		if replace_err != nil {return "", false, replace_err}
		text_owned = next
	}
	return text_owned, true, nil
}
