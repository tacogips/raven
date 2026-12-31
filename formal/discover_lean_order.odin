package formal

import "core:mem"
import "core:strings"

// The paths here are normalized project-relative paths from discovery.
lean_module_relative :: proc(root, path: string) -> string {
	if root == "." {return path}
	prefix := len(root)
	if len(path) <= prefix || path[prefix] != '/' || path[:prefix] != root {return ""}
	return path[prefix + 1:]
}

// Use the same path grammar as the Lean command.
lean_module_stem_valid :: proc(stem: string) -> bool {
	m := strings.trim_prefix(stem, ".raven/")
	if len(m) == 0 || !((m[0] >= 'A' && m[0] <= 'Z') || (m[0] >= 'a' && m[0] <= 'z')) {return false}
	for c in transmute([]byte)m {
		if !((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '/') {return false}
	}
	return !strings.contains(stem, "//") && !strings.has_suffix(stem, "/")
}

@(private)
lean_edges :: proc(w: ^Work, root: string, locals: []string) -> (edges: []int, err: mem.Allocator_Error) {
	list := make([dynamic]int, w.allocator) or_return
	for rel in locals {
		path, _ := path_join(root, rel, w.allocator) or_return
		for p, i in w.parts {
			if (p.kind == .Proof || p.kind == .Definitions) && p.path == path && p.root == root {
				append(&list, i) or_return
				break
			}
		}
	}
	// safety: the discovery arena owns the list; consumers borrow its contents.
	return list[:], nil
}

@(private)
lean_order_parts :: proc(w: ^Work) -> mem.Allocator_Error {
	// Infer the module root for leaves from the original (unadjusted) importer roots.
	for l in w.lean {
		if !l.rooted || len(l.locals) != 0 {continue}
		path := w.sources[l.source].path
		explicit := false
		for r in w.config.lean_roots {
			if r.path == path {explicit = true; break}
		}
		if explicit {continue}
		root := ""
		for importer in w.lean {
			if !importer.rooted {continue}
			rel := lean_module_relative(importer.root, path)
			if !has(importer.locals, rel) {continue}
			if root != "" && root != importer.root {root = ""; break}
			root = importer.root
		}
		if root == "" || !lean_module_stem_valid(strings.trim_suffix(lean_module_relative(root, path), ".lean")) {continue}
		for &p in w.parts {
			if (p.kind == .Proof || p.kind == .Definitions) && p.path == path {p.root = root; break}
		}
	}
	for &p in w.parts {
		#partial switch p.kind {
		case .Proof, .Definitions:
			for l in w.lean {
				if w.sources[l.source].path != p.path {continue}
				p.imported = lean_edges(w, p.root, l.locals) or_return
				break
			}
		case .Vectors:
			if !p.lean {continue}
			p.root = path_dir(p.path)
			for module, i in w.parts {
				if (module.kind == .Proof || module.kind == .Definitions) && module.path == p.path {
					p.root = module.root
					p.imported = make([]int, 1, w.allocator) or_return
					p.imported[0] = i
					break
				}
			}
		case .Bindings:
			p.imported = lean_edges(w, p.root, p.imports) or_return
		}
	}
	return nil
}

