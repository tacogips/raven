package ir

import args "args"
import "core:mem"
import "core:odin/ast"
import "core:odin/tokenizer"
import "core:os"
import "core:strings"

@(private)
Contract_Root :: struct {
    name, directory: string,
    opaque: bool,
}

@(private)
Contract_Policy :: struct {
    active: bool,
    roots: [dynamic]Contract_Root,
    // lifetime: keys and declarations belong to the syntax arena.
    packages: map[string]^Contract_Package,
    choices: map[string]int,
}

@(private)
contract_policy_present :: proc(opts: Options) -> bool {
    return len(opts.allow_odin) != 0 || len(opts.contract_roots) != 0 || opts.contracts != ""
}

// Inspect the raw path before the OS can normalize it. A root can be explicitly
// placed inside a project vendor subtree. Derived import components cannot.
@(private)
contract_directory :: proc(raw, cwd: string, a: mem.Allocator) -> (string, bool) {
    path, rest := cwd, raw
    when ODIN_OS == .Windows {
        normalized, err := os.replace_path_separators(rest, '/', a)
        if err != nil do return "", false
        rest = normalized
    }
    if os.is_absolute_path(rest) {
        first := strings.index_byte(rest, '/')
        if first < 0 do return "", false
        path, rest = rest[:first + 1], rest[first + 1:]
    }
    if strings.contains(rest, "\x00") do return "", false
    for part in strings.split_iterator(&rest, "/") {
        switch part {
        case "", ".":
        case "..":
            path = package_parent(path)
        case:
            joined, ok := package_join(path, part, a)
            if !ok || !contract_exact_directory(joined, a) do return "", false
            path = joined
        }
    }
    canonical, err := package_canonical(path, a)
    return path, err == nil && path == canonical
}

// Some filesystems accept a differently cased name without following a link.
@(private = "file")
contract_exact_directory :: proc(path: string, a: mem.Allocator) -> bool {
    info, err := os.lstat(path, a)
    if err != nil || info.type != .Directory || info.inode == 0 do return false
    siblings, read_err := os.read_all_directory_by_path(package_parent(path), a)
    if read_err != nil do return false
    for sibling in siblings {
        if sibling.name == os.base(path) do return true
    }
    return false
}

@(private)
contract_load_policy :: proc(c: ^Ctx, cwd: string, opts: Options) -> bool {
    if !contract_policy_present(opts) do return true
    g := c.graph
    if err := args.policy_error(c.advanced, opts.allow_odin, opts.contract_roots, opts.contracts); err != "" {
        diag(c, .E_IMPORT, package_span(c, "."), "%s", err)
        return false
    }
    if canonical, err := package_canonical(g.root, g.allocator); err != nil || canonical != g.root ||
       !contract_exact_directory(g.root, g.allocator) {
        diag(c, .E_IMPORT, package_span(c, "."), "entry directory has ambiguous spelling")
        return false
    }
    g.policy.active = true
    g.policy.roots.allocator = g.allocator
    for mappings, mode in ([2][]string{opts.allow_odin, opts.contract_roots}) {
        for mapping in mappings {
            name, raw, _ := args.root_parts(mapping)
            dir, ok := contract_directory(raw, cwd, g.allocator)
            if ok && name == "vendor" {
                expected, err := package_canonical(ODIN_ROOT + "vendor", g.allocator)
                ok = err == nil && expected == dir
            }
            if !ok || path_contains(dir, g.root) {
                diag(c, .E_IMPORT, package_span(c, "."), "unsafe collection root or entry inside root: %s", name)
                return false
            }
            for previous in g.policy.roots {
                if path_contains(dir, previous.directory) || path_contains(previous.directory, dir) {
                    diag(c, .E_IMPORT, package_span(c, "."), "overlapping collection roots: %s and %s", previous.name, name)
                    return false
                }
            }
            if n, err := append(&g.policy.roots, Contract_Root{name, dir, mode == 1}); err != nil || n != 1 {
                c.m.refused = true
                return false
            }
        }
    }
    if opts.contracts == "" do return !c.m.refused
    return contract_load_manifest(c, cwd, opts.contracts)
}

@(private)
contract_root :: proc(c: ^Ctx, name: string) -> (Contract_Root, bool) {
    for root in c.graph.policy.roots {
        if root.name == name do return root, true
    }
    return {}, false
}

@(private)
contract_path_parts :: proc(path: string) -> (collection, suffix: string, ok: bool) {
    colon := strings.index_byte(path, ':')
    if colon < 1 || colon == len(path) - 1 do return "", "", false
    collection, suffix = path[:colon], path[colon + 1:]
    rest := suffix
    for {
        part, remaining, more := split_component(rest, '/')
        if !package_component(part) || part == "." || part == ".." ||
           strings.equal_fold(part, "vendor") || (ODIN_OS == .Windows && strings.has_suffix(part, ".")) {
            return "", "", false
        }
        if !more do break
        rest = remaining
    }
    return collection, suffix, true
}

@(private)
contract_relative_allowed :: proc(c: ^Ctx, path, collection: string, imp: ^ast.Import_Decl) -> bool {
    for root in c.graph.policy.roots {
        if path_contains(root.directory, path) && root.name != collection {
            diag_node(c, .E_IMPORT, imp, "relative import enters mapped collection %s", root.name)
            return false
        }
    }
    if c.graph.policy.active && !contract_exact_directory(path, c.graph.allocator) {
        diag_node(c, .E_IMPORT, imp, "relative import has a missing, unsafe or ambiguous directory")
        return false
    }
    return true
}

@(private)
contract_import :: proc(c: ^Ctx, from: ^Package_Node, imp: ^ast.Import_Decl) -> ^Package_Node {
    literal := imp.relpath.text
    g := c.graph
    if strings.contains(literal, ":") {
        if len(literal) >= 3 && literal[0] == '"' && literal[len(literal) - 1] == '"' {
            logical := literal[1:len(literal) - 1]
            collection, suffix, valid := contract_path_parts(logical)
            root, listed := contract_root(c, collection)
            if valid && listed {
                contract := g.policy.packages[logical]
                if root.opaque && contract == nil {
                    diag_node(c, .E_IMPORT, imp, "package %s has no declared contract", logical)
                    return nil
                }
                path, ok := contract_directory(suffix, root.directory, g.allocator)
                if ok && path_contains(root.directory, path) {
                    identity, err := os.lstat(path, g.allocator)
                    if err == nil && identity.type == .Directory && identity.inode != 0 {
                        return visit_package(c, path, identity, imp, collection, logical, contract)
                    }
                }
            }
        }
        diag_node(c, .E_IMPORT, imp, "import %s contains a collection, vendor tree or unsafe path component", literal)
        return nil
    }

    boundary := g.boundary
    if from.collection != "" {
        root, _ := contract_root(c, from.collection)
        boundary = root.directory
    }
    path, id, ok := resolve_package_path(c, from.path, boundary, from.collection, imp)
    if !ok do return nil
    if from.collection == "" do return visit_package(c, path, id, imp)
    subpath := "."
    if path != boundary do subpath = path[len(boundary) + 1:]
    label, joined := strings.concatenate({from.collection, ":", subpath}, g.allocator)
    if joined != nil {
        c.m.refused = true
        return nil
    }
    return visit_package(c, path, id, imp, from.collection, label)
}

@(private)
contract_source_names :: proc(c: ^Ctx, input: Source_File) -> bool {
    if !strings.contains(input.src, CONTRACT_CHOICE_PREFIX) do return true
    t: tokenizer.Tokenizer
    tokenizer.init(&t, input.src, input.name, proc(_: tokenizer.Pos, _: string, _: ..any) {})
    for {
        token := tokenizer.scan(&t)
        if token.kind == .EOF do return true
        if token.kind == .Ident && strings.has_prefix(token.text, CONTRACT_CHOICE_PREFIX) {
            pos := token.pos
            diag(c, .E_CONTRACT, {intern(c, input.name), pos.line, pos.column, pos.line, pos.column}, "reserved choice identifier %s", token.text)
            return false
        }
    }
}
