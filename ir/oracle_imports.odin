package ir

import "core:odin/ast"

@(private)
Oracle_Library :: enum { None, Fmt, Json }

@(private)
bind_oracle_import :: proc(c: ^Ctx, file: ^Package_File, imp: ^ast.Import_Decl) -> (handled, ok: bool) {
    if !c.advanced || file == nil do return false, false
    library: Oracle_Library
    default_name: string
    switch imp.relpath.text {
    case "\"core:fmt\"": library, default_name = .Fmt, "fmt"
    case "\"core:encoding/json\"": library, default_name = .Json, "json"
    case: return false, false
    }
    name := imp.name.text if imp.name.text != "" else default_name
    if imp.is_using || len(imp.attributes) != 0 || name == "_" ||
       (imp.name.text != "" && imp.name.kind != .Ident) ||
       name in file.oracle_aliases || name in file.imports || (name == "spec" && file.spec) {
        diag_node(c, .E_IMPORT, imp, "duplicate or invalid binding '%s' for import %s", name, imp.relpath.text)
        return true, false
    }
    for _, bound in file.oracle_aliases {
        if bound == library {
            diag_node(c, .E_IMPORT, imp, "duplicate import %s", imp.relpath.text)
            return true, false
        }
    }
    if file.oracle_aliases == nil {
        file.oracle_aliases = make(map[string]Oracle_Library, c.entries.allocator)
    }
    file.oracle_aliases[name] = library
    if file.oracle_aliases[name] != library do c.m.refused = true
    return true, !c.m.refused
}

@(private)
oracle_selector :: proc(c: ^Ctx, expr: ^ast.Expr) -> (Oracle_Library, string) {
    if c.active_file == nil || len(c.active_file.oracle_aliases) == 0 || expr == nil do return .None, ""
    selector, selected := ast.unparen_expr(expr).derived_expr.(^ast.Selector_Expr)
    if !selected || selector.op.kind != .Period || selector.expr == nil do return .None, ""
    id, named := ast.unparen_expr(selector.expr).derived_expr.(^ast.Ident)
    if !named do return .None, ""
    if c.fn != nil {
        if _, shadowed := lookup_local(c.fn, id.name); shadowed || id.name in c.fn.promoted do return .None, ""
    }
    if c.subst != nil {
        if _, shadowed := subst_find(c.subst, id.name); shadowed do return .None, ""
    }
    return c.active_file.oracle_aliases[id.name], selector.field.name
}

@(private)
oracle_unsupported :: proc(c: ^Ctx, at: ^ast.Node, library: Oracle_Library, name: string) {
    pkg := "fmt" if library == .Fmt else "json"
    diag_node(c, .E_UNSUPPORTED_SYNTAX, at, "%s.%s is unsupported in this contract position", pkg, name)
}

// lifetime: the returned call is part of the operand's syntax tree.
@(private)
oracle_call :: proc(c: ^Ctx, expr: ^ast.Expr) -> (call: ^ast.Call_Expr, library: Oracle_Library, name: string) {
    if expr == nil || c.active_file == nil || len(c.active_file.oracle_aliases) == 0 do return
    call, _ = ast.unparen_expr(expr).derived_expr.(^ast.Call_Expr)
    if call != nil do library, name = oracle_selector(c, call.expr)
    return
}

@(private)
oracle_positional :: proc(call: ^ast.Call_Expr) -> bool {
    if call.ellipsis.text != "" || call.inlining != .None || call.tailing != .None do return false
    for arg in call.args {
        if _, named := ast.unparen_expr(arg).derived_expr.(^ast.Field_Value); named do return false
    }
    return true
}

@(private)
oracle_builtin_name :: proc(c: ^Ctx, expr: ^ast.Expr, name: string) -> bool {
    if oracle_ident(expr) != name || name in c.by_name do return false
    if c.active_file != nil && (name in c.active_file.imports || name in c.active_file.oracle_aliases) do return false
    if c.fn != nil {
        if _, shadowed := lookup_local(c.fn, name); shadowed || name in c.fn.promoted do return false
    }
    return true
}
