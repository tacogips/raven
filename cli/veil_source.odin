package main

import "core:fmt"
import "core:os"
import "core:strings"
import "../formal"

Veil_Source :: struct {
	spec, wrapper, import_path, mirror: string,
	texts: []string,
	main_text: string,
}

// Copy the transitive imports before starting Quint. Preserve the lexical
// layout Quint uses for relative imports, including through source symlinks.
veil_snapshot :: proc(dir, spec: string, collect := false) -> (source: Veil_Source, problem: string) {
	when ODIN_OS == .Windows {return {spec = spec}, ""}
	original, err := os.clean_path(absolute(spec), context.allocator)
	if err != nil || !is_absolute(original) {return {}, fmt.aprintf("cannot resolve Quint specification %s", spec)}
	mirror := join_path(dir, "sources")
	pending := make([dynamic]string)
	append(&pending, original)
	seen := make(map[string]bool)
	seen[original] = true
	texts: [dynamic]string
	if collect {texts.allocator = context.allocator}
	for i := 0; i < len(pending); i += 1 {
		path := pending[i]
		info, access := stat_entry(path, true)
		if access != 0 || info.kind != .Regular {return {}, fmt.aprintf("cannot read Quint specification %s", path)}
		text, read := read_text(path)
		if !read {return {}, fmt.aprintf("cannot read Quint specification %s", path)}
		if collect {
			if _, append_err := append(&texts, text); append_err != nil {return {}, "cannot collect snapshot sources"}
			if i == 0 {source.main_text = text}
		}
		copy := strings.concatenate({mirror, path})
		if !mkdir_p(dirname(copy)) {return {}, fmt.aprintf("cannot prepare source snapshot for %s", path)}
		if write_err := os.write_entire_file(copy, text); write_err != nil {
			return {}, fmt.aprintf("cannot copy Quint specification %s: %v", path, write_err)
		}
		imports, scan_err := formal.quint_source_imports(text, context.allocator)
		if scan_err != nil {return {}, fmt.aprintf("cannot scan imports of %s: %v", path, scan_err)}
		for dependency in imports {
			suffix := strings.concatenate({dependency, ".qnt"})
			target, target_err := os.clean_path(join_path(dirname(path), suffix), context.allocator)
			internal, internal_err := os.clean_path(join_path(dirname(copy), suffix), context.allocator)
			if is_absolute(dependency) || strings.contains(dependency, "\x00") ||
			   target_err != nil || internal_err != nil || internal != strings.concatenate({mirror, target}) {
				return {}, fmt.aprintf("cannot snapshot Quint import %q in %s", dependency, path)
			}
			if !seen[target] {
				seen[target] = true
				append(&pending, target)
			}
		}
	}
	// safety: snapshot texts and their backing array live in the command arena.
	source.texts = texts[:]
	source.spec = strings.concatenate({mirror, original})
	source.mirror = mirror
	source.import_path = strings.concatenate({"./", strings.trim_suffix(basename(original), ".qnt")})
	base := dirname(source.spec)
	source.wrapper = join_path(base, "raven_check.qnt")
	for index := 1; path_lexists(source.wrapper); index += 1 {
		source.wrapper = join_path(base, fmt.tprintf("raven_check_%d.qnt", index))
	}
	return
}
