package ir

import "core:fmt"
import "core:odin/ast"
import "core:strings"

@(private)
Package_Scope :: struct {
    // lifetime: these references are scoped to the active syntax arena.
    file:      ^Package_File,
    names:     map[string]^Entry,
    spec_name: string,
}

@(private)
activate_package_file :: proc(c: ^Ctx, file: ^Package_File) -> Package_Scope {
    prior := Package_Scope{c.active_file, c.by_name, c.spec_name}
    if file != nil {
        c.active_file = file
        c.by_name = file.lookup if len(file.names) != 0 else file.pkg.by_name
        c.spec_name = "spec" if file.spec else ""
    }
    return prior
}

@(private)
restore_package_scope :: proc(c: ^Ctx, prior: Package_Scope) {
    c.active_file, c.by_name, c.spec_name = prior.file, prior.names, prior.spec_name
}

@(private)
File_When :: struct {
    // lifetime: the syntax arena owns the statement and its file.
    stmt: ^ast.When_Stmt,
    file: ^Package_File,
}

@(private)
collect_package_decls :: proc(c: ^Ctx, pkg: ^Package_Node) {
    for file in pkg.files {
        if c.m.refused do return
        f := file.syntax
        if c.graph != nil do hash_source(c, {f.fullpath, f.src})
        prior := activate_package_file(c, file)
        collect_decls(c, f)
        restore_package_scope(c, prior)
    }
    refresh_file_views(c, pkg)
}

@(private)
init_file_names :: proc(c: ^Ctx, file: ^Package_File) {
    if len(file.names) != 0 do return
    a := c.entries.allocator
    file.names = make(map[string]^Entry, a)
    file.lookup = make(map[string]^Entry, a)
}

@(private)
refresh_file_views :: proc(c: ^Ctx, pkg: ^Package_Node) {
    for file in pkg.files {
        if c.m.refused do return
        if len(file.names) == 0 do continue
        for key, entry in pkg.by_name {
            file.lookup[key] = entry
        }
        for key, entry in file.names {
            file.lookup[key] = entry
        }
    }
}

@(private)
graph_reserved :: proc(c: ^Ctx, name: string) -> bool {
    return is_reserved_name(name) || (c.m.linked && strings.has_prefix(name, "RvnDep")) ||
           (c.advanced && (strings.has_prefix(name, PTR_PREFIX) || strings.has_prefix(name, "RvnFile") || (strings.has_prefix(name, "RvnValueEq") || oracle_choice_name(name))))
}

@(private)
add_package_origin :: proc(c: ^Ctx, e: ^Entry, source_name: string) -> bool {
    pkg := e.file.pkg
    if e.visibility == .File {
        e.name = intern(c, fmt.aprintf("RvnFile%d_%d_%s", pkg.index, e.file.ordinal, source_name, allocator = c.m.alloc))
    } else if pkg.index != 0 {
        e.name = intern(c, fmt.aprintf("RvnDep%d_%s", pkg.index, source_name, allocator = c.m.alloc))
    }
    if c.m.refused {
        return false
    }
    if e.name in c.m.origins {
        diag_node(c, .E_DUPLICATE_DECL, e.vd, "linked declaration name '%s' collides", e.name)
        return false
    }
    directory := intern(c, pkg.label)
    c.m.origins[e.name] = {directory, source_name, pkg.index, !e.is_private}
    if e.name not_in c.m.origins {
        c.m.refused = true
    }
    return !c.m.refused
}

@(private)
unshadowed_package_alias :: proc(c: ^Ctx, selector: ^ast.Selector_Expr) -> ^Package_Node {
    if c.active_file == nil || selector.op.kind != .Period {
        return nil
    }
    id, ok := selector_alias(selector)
    if !ok {
        return nil
    }
    pkg := c.active_file.imports[id.name]
    if pkg == nil do return nil
    if c.fn != nil {
        if _, local := lookup_local(c.fn, id.name); local {
            if pkg.stdlib != .Invalid do record_stdlib_selector(c, selector)
            return nil
        }
    }
    if c.subst != nil {
        if _, bound := subst_find(c.subst, id.name); bound {
            if pkg.stdlib != .Invalid do record_stdlib_selector(c, selector)
            return nil
        }
    }
    return pkg
}

// matched distinguishes a bad reference through an import from a field selector.
// lifetime: the returned entry belongs to the active frontend context.
@(private)
qualified_entry :: proc(c: ^Ctx, expr: ^ast.Expr) -> (entry: ^Entry, matched: bool) {
    if c.active_file == nil || expr == nil {
        return nil, false
    }
    selector, ok := ast.unparen_expr(expr).derived_expr.(^ast.Selector_Expr)
    if !ok {
        return nil, false
    }
    if library, name := oracle_selector(c, expr); library != .None {
        oracle_unsupported(c, expr, library, name)
        return nil, true
    }
    pkg := unshadowed_package_alias(c, selector)
    if pkg == nil {
        return nil, false
    }
    if pkg.stdlib != .Invalid {
        diag_node(c, .E_IMPORT, selector, "standard library member '%s.%s' requires a modelled value call", pkg.name, selector.field.name)
        return nil, true
    }
    e, found := pkg.by_name[selector.field.name]
    if !found || e.is_private {
        diag_node(c, .E_IMPORT, selector, "package '%s' has no accessible member '%s'", pkg.name, selector.field.name)
        return nil, true
    }
    return e, true
}

@(private)
reject_dependency_effects :: proc(c: ^Ctx, slices: bool) {
    if !c.m.linked {
        return
    }
    for &p in c.m.procs {
        if c.m.origins[p.name].index == 0 {
            continue
        }
        effect := p.kind == .State_Update
        for mode in p.param_modes {
            effect ||= mode == .Mut_Ptr || (slices && mode == .Mut_Slice)
        }
        if effect {
            diag(c, .E_IMPORT, p.span, "dependency procedure '%s' must not take a pointer or write through a slice", c.m.origins[p.name].source_name)
        }
    }
}

@(private)
is_vector_proc :: proc(m: ^Module, p: ^Proc_Decl) -> bool {
    if m.fragment == .Advanced && strings.has_prefix(p.name, "RvnValueEq") do return false
    origin, found := m.origins[p.name]
    if !found do return !m.linked
    return origin.index == 0 && origin.visible
}
