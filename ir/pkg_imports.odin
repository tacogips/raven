package ir

import "core:fmt"
import "core:mem"
import "core:odin/ast"
import "core:os"
import "core:slice"
import "core:strings"

@(private)
Package_Graph :: struct {
    allocator: mem.Allocator,
    boundary:  string,
    root:      string,
    policy:    Contract_Policy,
    // lifetime: package and file records are individually allocated in the syntax arena.
    visiting:  [dynamic]^Package_Node,
    ordered:   [dynamic]^Package_Node,
    seen:      map[string]^Package_Node,
}

@(private)
Package_Node :: struct {
    path, label, name: string,
    identity:         os.File_Info,
    index:            int, // zero for entry, one-based postorder for dependencies
    done:             bool,
    stdlib:           Stdlib_Package,
    stdlib_used:      bool,
    stdlib_import:    ^ast.Import_Decl, // lifetime: the syntax arena owns the declaration.
    collection:       string,
    contract:         ^Contract_Package, // lifetime: the syntax arena owns the validated manifest
    // lifetime: the syntax arena owns the file records and their import bindings.
    files:            [dynamic]^Package_File,
    by_name:          map[string]^Entry,
}

@(private)
Package_File :: struct {
    // lifetime: the syntax arena owns the AST, package and import targets.
    syntax:  ^ast.File,
    pkg:     ^Package_Node,
    imports: map[string]^Package_Node,
    spec:    bool,
    oracle_aliases: map[string]Oracle_Library,
    visibility: File_Visibility,
    ordinal: int,
    names:   map[string]^Entry, // file declarations only
    lookup:  map[string]^Entry, // overlays names on the package view

}

@(private)
package_span :: proc(c: ^Ctx, path: string) -> Source_Span {
    return {intern(c, path), 1, 1, 1, 1}
}

// Safe in both a generated source comment and an Odin quoted import.
@(private)
package_component :: proc(part: string) -> bool {
    if part == "" {
        return false
    }
    for b in transmute([]byte)part {
        if !((b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') ||
             (b >= '0' && b <= '9') || b == '_' || b == '-' || b == '.') {
            return false
        }
    }
    return true
}

// Split rather than compare path prefixes: a sibling with a shared spelling
// is never inside the boundary. All canonical paths use slash separators.
@(private)
path_contains :: proc(parent, child: string) -> bool {
    parent, child := parent, child
    for {
        a, ar, more := split_component(parent, '/')
        b, br, below := split_component(child, '/')
        if !more && a == "" {
            return true
        }
        if a != b {
            return false
        }
        if !more {
            return true
        }
        if !below {
            return ar == ""
        }
        parent, child = ar, br
    }
}

@(private)
package_canonical :: proc(path: string, a: mem.Allocator) -> (string, os.Error) {
    full, err := os.get_absolute_path(path, a)
    if err != nil {
        return "", err
    }
    when ODIN_OS == .Windows {
        return os.replace_path_separators(full, '/', a)
    } else {
        return full, nil
    }
}

@(private)
package_join :: proc(dir, child: string, a: mem.Allocator) -> (string, bool) {
    // Leave the root slash intact and avoid a duplicate separator.
    base := strings.trim_suffix(dir, "/")
    if len(base) > max(int) - len(child) - 1 {
        return "", false
    }
    full, err := strings.concatenate({base, "/", child}, a)
    return full, err == nil
}

@(private = "file")
package_relative :: proc(root, target: string, a: mem.Allocator) -> (string, bool) {
    root, target := root, target
    for {
        r, rr, rm := split_component(root, '/')
        t, tr, tm := split_component(target, '/')
        if r != t {
            break
        }
        root, target = rr, tr
        if !rm || !tm {
            break
        }
    }
    sb := strings.builder_make(a)
    for root != "" {
        if n, err := strings.write_string(&sb, "../"); n != 3 || err != nil {
            return "", false
        }
        _, root, _ = split_component(root, '/')
    }
    if n, err := strings.write_string(&sb, target); n != len(target) || err != nil {
        return "", false
    }
    // lifetime: the syntax arena owns the builder storage until lowering ends.
    return strings.trim_suffix(strings.to_string(sb), "/"), true
}

@(private)
package_parent :: proc(path: string) -> string {
    parent := path[:strings.last_index_byte(path, '/') + 1]
    return parent if parent == "/" || strings.has_suffix(parent, ":/") else strings.trim_suffix(parent, "/")
}

// Inspect the raw spelling before normalizing away detours.
@(private = "file")
checked_directory :: proc(raw, cwd: string, a: mem.Allocator) -> (string, bool) {
    rest := raw
    when ODIN_OS == .Windows {
        normalized, err := os.replace_path_separators(rest, '/', a)
        if err != nil do return "", false
        rest = normalized
    }
    path := cwd
    if os.is_absolute_path(rest) {
        start := strings.index_byte(rest, '/')
        if start < 0 do return "", false
        path, rest = rest[:start + 1], rest[start + 1:]
    }
    if path == "" || strings.contains(rest, "\x00") do return "", false
    prefix := path
    for part in strings.split_iterator(&prefix, "/") {
        if strings.equal_fold(part, "vendor") do return "", false
    }
    for {
        part, remaining, more := split_component(rest, '/')
        switch part {
        case "", ".":
        case "..":
            path = package_parent(path)
        case:
            if strings.equal_fold(part, "vendor") ||
               (ODIN_OS == .Windows && (strings.contains(part, ":") || strings.has_suffix(part, ".") || strings.has_suffix(part, " "))) {
                return "", false
            }
            joined: bool
            path, joined = package_join(path, part, a)
            if !joined do return "", false
            info, err := os.lstat(path, a)
            if err != nil || info.type != .Directory do return "", false
        }
        if !more do break
        rest = remaining
    }
    return path, true
}

@(private)
advanced_file_operand :: proc(path: string, a: mem.Allocator) -> bool {
    dir, _ := os.split_path(path)
    cwd, err := package_canonical(".", a)
    if err != nil do return false
    _, ok := checked_directory(dir, cwd, a)
    if !ok do return false
    info, stat_err := os.lstat(path, a)
    return stat_err != nil || info.type != .Symlink
}

@(private = "file")
workspace_boundary :: proc(root, cwd, override: string, a: mem.Allocator) -> (string, bool) {
    if override != "" {
        path, ok := checked_directory(override, cwd, a)
        return path, ok && path_contains(path, root)
    }
    for dir := root; ; dir = package_parent(dir) {
        marked := false
        for marker in ([2]string{"raven.json", ".git"}) {
            path, joined := package_join(dir, marker, a)
            if !joined do return "", false
            info, err := os.lstat(path, a)
            if err == .Not_Exist do continue
            if err != nil || (info.type != .Regular && !(marker == ".git" && info.type == .Directory)) {
                return "", false
            }
            marked = true
        }
        if marked do return dir, true
        if package_parent(dir) == dir do break
    }
    return (cwd if path_contains(cwd, root) else root), true
}

@(private)
discover_packages :: proc(c: ^Ctx, directory: string, opts: Options, a: mem.Allocator) {
    cwd, cwd_err := package_canonical(".", a)
    root, valid := checked_directory(directory, cwd, a)
    if cwd_err != nil || !valid {
        diag(c, .E_IMPORT, package_span(c, directory), "package path has a missing, symlinked or unsafe directory component")
        return
    }
    boundary, bounded := workspace_boundary(root, cwd, opts.workspace_root, a)
    if !bounded {
        diag(c, .E_IMPORT, package_span(c, directory), "workspace marker or override is unsafe, unreadable or outside the entry's ancestors")
        return
    }
    info, stat_err := os.lstat(root, a)
    if stat_err != nil || info.type != .Directory {
        diag(c, .E_IO, package_span(c, directory), "cannot identify package directory")
        return
    }
    // lifetime: the graph and all AST references are owned by the syntax arena.
    graph, graph_err := new(Package_Graph, a)
    if graph_err != nil {
        c.m.refused = true
        return
    }
    graph.allocator = a
    graph.boundary = boundary
    graph.root = root
    graph.seen = make(map[string]^Package_Node, a)
    graph.visiting.allocator = a
    graph.ordered.allocator = a
    c.graph = graph
    if !contract_load_policy(c, cwd, opts) {
        c.m.rejected = true
        return
    }
    visit_package(c, root, info, nil)
}

@(private)
visit_package :: proc(c: ^Ctx, path: string, identity: os.File_Info, edge: ^ast.Import_Decl, collection := "", logical := "", contract: ^Contract_Package = nil) -> ^Package_Node {
    g := c.graph
    if c.m.refused || c.m.rejected {
        return nil
    }
    if prior, found := g.seen[path]; found {
        if !prior.done {
            chain := strings.builder_make(g.allocator)
            for node in g.visiting {
                fmt.sbprintf(&chain, "%s -> ", node.label if node.label != "" else ".")
            }
            diag_node(c, .E_IMPORT, edge, "import cycle: %s%s", strings.to_string(chain), prior.label if prior.label != "" else ".")
            return nil
        }
        return prior
    }
    if edge != nil {
        if len(g.visiting) >= 64 {
            diag_node(c, .E_IMPORT, edge, "local import %s exceeds the 64-package depth limit", edge.relpath.text)
            return nil
        }
        for _, prior in g.seen {
            if os.same_file(prior.identity, identity) {
                diag_node(c, .E_IMPORT, edge, "local import %s aliases a package directory with a different spelling", edge.relpath.text)
                return nil
            }
        }
    }
    // lifetime: the syntax arena owns the node through all graph and lowering passes.
    pkg, alloc_err := new(Package_Node, g.allocator)
    if alloc_err != nil {
        c.m.refused = true
        return nil
    }
    pkg.path, pkg.identity = path, identity
    label, relative_ok := package_relative(g.root, path, g.allocator)
    if !relative_ok {
        c.m.refused = true
        return nil
    }
    pkg.label = logical if collection != "" else label
    pkg.collection, pkg.contract = collection, contract
    pkg.files.allocator = g.allocator
    pkg.by_name = make(map[string]^Entry, g.allocator)
    g.seen[path] = pkg
    if g.seen[path] != pkg || c.m.refused {
        c.m.refused = true
        return nil
    }
    if count, err := append(&g.visiting, pkg); err != nil || count != 1 || c.m.refused {
        c.m.refused = true
        return nil
    }
    defer pop(&g.visiting)
    if pkg.contract != nil {
        if !contract_read_stub(c, pkg) {
            c.m.rejected = true
            return nil
        }
    } else {
        read_package(c, pkg)
    }
    if c.m.refused || c.m.rejected {
        return nil
    }
    for file in pkg.files {
        for decl in file.syntax.decls {
            if imp, ok := decl.derived_stmt.(^ast.Import_Decl); ok {
                if !bind_package_import(c, file, imp) {
                    return nil
                }
            }
        }
    }
    if edge != nil {
        pkg.index = len(g.ordered) + 1
    }
    if count, err := append(&g.ordered, pkg); err != nil || count != 1 {
        c.m.refused = true
        return nil
    }
    pkg.done = true
    return pkg
}

@(private = "file")
read_package :: proc(c: ^Ctx, pkg: ^Package_Node) {
    a := c.graph.allocator
    // lifetime: this call owns the directory handle until the explicit close.
    dir, err := os.open(pkg.path)
    if err != nil || dir == nil {
        diag(c, .E_IO, package_span(c, pkg.label), "cannot open package directory")
        return
    }
    infos, read_err := os.read_all_directory(dir, a)
    close_err := os.close(dir)
    if read_err != nil || close_err != nil {
        diag(c, .E_IO, package_span(c, pkg.label), "cannot read or close package directory")
        return
    }
    slice.sort_by(infos, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
    for info in infos {
        if c.m.refused || c.m.rejected {
            return
        }
        if !strings.has_suffix(info.name, ".odin") || strings.has_suffix(info.name, "_test.odin") {
            continue
        }
        if !package_component(info.name) {
            diag(c, .E_IO, package_span(c, pkg.label), "unsafe Odin source filename")
            return
        }
        if !read_package_file(c, pkg, info.name) {
            return
        }
    }
    if len(pkg.files) == 0 {
        diag(c, .E_IO, package_span(c, pkg.label if pkg.label != "" else "."), "no selected .odin files")
    }
}

@(private = "file")
read_package_file :: proc(c: ^Ctx, pkg: ^Package_Node, name: string) -> bool {
    a := c.graph.allocator
    label := name
    if pkg.label != "" {
        ok: bool
        label, ok = package_join(pkg.label, name, a)
        if !ok {
            c.m.refused = true
            return false
        }
    }
    full, joined := package_join(pkg.path, name, a)
    if !joined {
        c.m.refused = true
        return false
    }
    info, stat_err := os.lstat(full, a)
    if stat_err != nil || info.type != .Regular {
        // Never open a non-regular source. A nonmatching suffix is enough
        // to skip it without following a link or waiting on a device or pipe.
        if stat_err == nil && info.type != .Symlink && build_suffix_for_unreadable(name, c.target) {
            return true
        }
        diag(c, .E_IO, package_span(c, label), "source must be a readable regular file without symlinks")
        return false
    }
    if info.size < 0 || u64(info.size) > u64(max(int)) {
        diag(c, .E_IO, package_span(c, label), "source size is not representable")
        return false
    }
    // lifetime: this call owns the source handle until the explicit close.
    handle, open_err := os.open(full)
    if open_err != nil || handle == nil {
        diag(c, .E_IO, package_span(c, label), "cannot open source")
        return false
    }
    data, read_err := os.read_entire_file(handle, a)
    close_err := os.close(handle)
    if read_err != nil || close_err != nil || i64(len(data)) != info.size {
        diag(c, .E_IO, package_span(c, label), "cannot read or close stable source")
        return false
    }
    input := Source_File{label, string(data)}
    selected := include_source(c, input, true)
    if selected.choice != .Include {
        return !c.m.rejected && !c.m.refused
    }
    if c.graph.policy.active && !contract_source_names(c, input) do return false
    parsed := parse_one(c, input, a)
    if parsed == nil || c.m.refused {
        return false
    }
    if pkg.name != "" && pkg.name != parsed.pkg_name {
        diag(c, .E_PARSE, package_span(c, label), "package '%s' differs from '%s'", parsed.pkg_name, pkg.name)
        return false
    }
    pkg.name = parsed.pkg_name
    return append_package_file(c, pkg, parsed, selected.visibility) != nil
}

// lifetime: the syntax arena owns the returned file and its lookup tables.
@(private)
append_package_file :: proc(c: ^Ctx, pkg: ^Package_Node, parsed: ^ast.File, visibility: File_Visibility) -> ^Package_File {
    a := c.entries.allocator
    file, alloc_err := new(Package_File, a)
    if alloc_err != nil {
        c.m.refused = true
        return nil
    }
    file.syntax, file.pkg = parsed, pkg
    file.visibility, file.ordinal = visibility, len(pkg.files)
    file.imports = make(map[string]^Package_Node, a)
    if count, err := append(&pkg.files, file); err != nil || count != 1 {
        c.m.refused = true
        return nil
    }
    return file
}

@(private = "file")
bind_package_import :: proc(c: ^Ctx, file: ^Package_File, imp: ^ast.Import_Decl) -> bool {
    if handled, ok := bind_oracle_import(c, file, imp); handled do return ok
    literal := imp.relpath.text
    if strings.trim(literal, "\"\x60") == "raven:spec" {
        if imp.name.text != "" || imp.is_using || len(imp.attributes) != 0 || file.spec || "spec" in file.imports || "spec" in file.oracle_aliases {
            diag_node(c, .E_IMPORT, imp, "duplicate or invalid import %s", literal)
            return false
        }
        file.spec = true
        return true
    }
    binding := imp.name.text
    if imp.is_using || len(imp.attributes) != 0 || binding == "_" ||
       (binding != "" && imp.name.kind != .Ident) {
        diag_node(c, .E_IMPORT, imp, "invalid binding for local import %s", literal)
        return false
    }
    if handled, ok := bind_stdlib_import(c, file, imp); handled do return ok
    target := contract_import(c, file.pkg, imp)
    if target == nil {
        return false
    }
    if binding == "" {
        binding = os.base(target.path) if target.collection != "" else target.name
    }
    if binding == "" || binding == "_" || binding in file.imports || binding in file.oracle_aliases || (binding == "spec" && file.spec) {
        diag_node(c, .E_IMPORT, imp, "duplicate or invalid binding '%s' for import %s", binding, literal)
        return false
    }
    file.imports[binding] = target
    if file.imports[binding] != target {
        c.m.refused = true
    }
    return !c.m.refused
}

@(private)
resolve_package_path :: proc(c: ^Ctx, dir, boundary, collection: string, imp: ^ast.Import_Decl) -> (string, os.File_Info, bool) {
    g := c.graph
    literal := imp.relpath.text
    if len(literal) < 3 || literal[0] != '"' || literal[len(literal) - 1] != '"' || literal[1] == '/' {
        diag_node(c, .E_IMPORT, imp, "import %s must be an ordinary quoted relative directory", literal)
        return "", {}, false
    }
    rest := literal[1:len(literal) - 1]
    path := dir
    identity: os.File_Info
    for {
        part, remaining, more := split_component(rest, '/')
        switch part {
        case ".":
        case "..":
            if path == boundary {
                diag_node(c, .E_IMPORT, imp, "import %s escapes the workspace", literal)
                return "", {}, false
            }
            path = package_parent(path)
        case:
            if !package_component(part) || strings.equal_fold(part, "vendor") ||
               (ODIN_OS == .Windows && strings.has_suffix(part, ".")) {
                diag_node(c, .E_IMPORT, imp, "import %s contains a collection, vendor tree or unsafe path component", literal)
                return "", {}, false
            }
            joined: bool
            path, joined = package_join(path, part, g.allocator)
            if !joined {
                c.m.refused = true
                return "", {}, false
            }
        }
        if !path_contains(boundary, path) {
            diag_node(c, .E_IMPORT, imp, "import %s escapes the workspace", literal)
            return "", {}, false
        }
        if !contract_relative_allowed(c, path, collection, imp) do return "", {}, false
        err: os.Error
        identity, err = os.lstat(path, g.allocator)
        if err != nil || identity.type != .Directory || identity.inode == 0 {
            diag_node(c, .E_IMPORT, imp, "import %s has a missing, symlinked or unidentifiable directory component", literal)
            return "", {}, false
        }
        if !more {
            break
        }
        rest = remaining
    }
    canonical, err := package_canonical(path, g.allocator)
    if err != nil || canonical != path {
        diag_node(c, .E_IMPORT, imp, "import %s has ambiguous directory spelling", literal)
        return "", {}, false
    }
    return path, identity, !c.m.refused
}

@(private)
lower_graph :: proc(c: ^Ctx) {
    nodes := c.graph.ordered
    if len(nodes) == 0 {
        c.m.rejected = true
        return
    }
    c.m.linked = len(nodes) > 1
    c.m.package_name = intern(c, nodes[len(nodes) - 1].name)
    for node in nodes {
        collect_package_decls(c, node)
    }
    lower_entries(c, nodes[len(nodes) - 1])
}
