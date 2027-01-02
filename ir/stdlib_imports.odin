package ir

import "core:odin/ast"

@(private)
Stdlib_Package :: enum u8 { Invalid, Mem, Runtime, Math, Intrinsics, Slice, Strings, Utf8 }

@(private)
Stdlib_Member :: enum u8 {
    Invalid, Align_Int, Align_Uint, Floor_Div, Floor_Mod, Count_Ones, Byte_Swap,
    Contains, Equal, Has_Prefix, Has_Suffix, Rune_Count,
}

@(private = "file")
stdlib_package :: proc(literal: string) -> (Stdlib_Package, string) {
    switch literal {
    case "\"core:mem\"":          return .Mem, "mem"
    case "\"base:runtime\"":      return .Runtime, "runtime"
    case "\"core:math\"":         return .Math, "math"
    case "\"base:intrinsics\"":   return .Intrinsics, "intrinsics"
    case "\"core:slice\"":        return .Slice, "slice"
    case "\"core:strings\"":      return .Strings, "strings"
    case "\"core:unicode/utf8\"": return .Utf8, "utf8"
    }
    return .Invalid, ""
}

@(private)
stdlib_member :: proc(pkg: Stdlib_Package, name: string) -> Stdlib_Member {
    switch pkg {
    case .Invalid:
    case .Mem, .Runtime:
        if name == "align_forward_int" do return .Align_Int
        if name == "align_forward_uint" do return .Align_Uint
    case .Math:
        if name == "floor_div" do return .Floor_Div
        if name == "floor_mod" do return .Floor_Mod
    case .Intrinsics:
        if name == "count_ones" do return .Count_Ones
        if name == "byte_swap" do return .Byte_Swap
    case .Slice:
        if name == "contains" do return .Contains
        if name == "equal" do return .Equal
    case .Strings:
        if name == "has_prefix" do return .Has_Prefix
        if name == "has_suffix" do return .Has_Suffix
    case .Utf8:
        if name == "rune_count_in_string" do return .Rune_Count
    }
    return .Invalid
}

@(private)
bind_stdlib_import :: proc(c: ^Ctx, file: ^Package_File, imp: ^ast.Import_Decl) -> (handled, ok: bool) {
    if !c.advanced || file == nil do return false, false
    pkg, default_alias := stdlib_package(imp.relpath.text)
    if pkg == .Invalid do return false, false
    binding := imp.name.text
    if imp.is_using || len(imp.attributes) != 0 || binding == "_" ||
       (binding != "" && imp.name.kind != .Ident) {
        diag_node(c, .E_IMPORT, imp, "invalid binding for standard library import %s", imp.relpath.text)
        return true, false
    }
    if binding == "" do binding = default_alias
    if binding in file.imports || (binding == "spec" && file.spec) {
        diag_node(c, .E_IMPORT, imp, "duplicate binding '%s' for import %s", binding, imp.relpath.text)
        return true, false
    }
    // lifetime: the syntax arena owns the placeholder and declaration.
    target, err := new(Package_Node, c.entries.allocator)
    if err != nil {
        c.m.refused = true
        return true, false
    }
    target.stdlib = pkg
    target.name = imp.relpath.text[1:len(imp.relpath.text) - 1]
    target.stdlib_import = imp
    file.imports[binding] = target
    if file.imports[binding] != target do c.m.refused = true
    return true, !c.m.refused
}

// lifetime: the alias belongs to the selector's source AST.
@(private)
selector_alias :: proc(selector: ^ast.Selector_Expr) -> (^ast.Ident, bool) {
    if selector.expr == nil do return nil, false
    return ast.unparen_expr(selector.expr).derived_expr.(^ast.Ident)
}

@(private)
record_stdlib_selector :: proc(c: ^Ctx, selector: ^ast.Selector_Expr) {
    if c.stdlib_selectors.allocator.procedure == nil {
        c.stdlib_selectors.allocator = c.entries.allocator
    }
    c.stdlib_selectors[selector] = true
    if selector not_in c.stdlib_selectors do c.m.refused = true
}

@(private = "file")
Stdlib_Audit :: struct {
    // lifetime: the load owns the context and the syntax arena owns the file.
    c: ^Ctx,
    file: ^Package_File,
}

@(private = "file")
audit_stdlib_node :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    audit := cast(^Stdlib_Audit)v.data // lifetime: the synchronous walk borrows the caller's stack.
    c := audit.c
    if node == nil || !module_ok(c.m) do return nil
    #partial switch n in node.derived {
    case ^ast.Import_Decl:
        diag_node(c, .E_IMPORT, n, "nested import %s is unsupported", n.relpath.text)
    case ^ast.Foreign_Import_Decl:
        diag_node(c, .E_FOREIGN, n, "foreign imports are not part of the verified fragment")
    case ^ast.Foreign_Block_Decl:
        diag_node(c, .E_FOREIGN, n, "foreign blocks are not part of the verified fragment")
    case ^ast.Selector_Expr:
        if n not_in c.stdlib_selectors {
            if id, named := selector_alias(n); named {
                if pkg := audit.file.imports[id.name]; pkg != nil && pkg.stdlib != .Invalid {
                    diag_node(c, .E_IMPORT, n, "unverified standard library reference '%s.%s'", pkg.name, n.field.name)
                }
            }
        }
    }
    return v if module_ok(c.m) else nil
}

@(private)
audit_stdlib_imports :: proc(c: ^Ctx, pkg: ^Package_Node) {
    for file in pkg.files {
        audit := Stdlib_Audit{c, file}
        visitor := ast.Visitor{audit_stdlib_node, &audit} // lifetime: walk returns before audit leaves scope.
        for decl in file.syntax.decls {
            if !module_ok(c.m) do return
            if _, top_level := decl.derived_stmt.(^ast.Import_Decl); !top_level {
                ast.walk(&visitor, decl)
            }
        }
        // Visit imports in source order for a stable first diagnostic.
        for decl in file.syntax.decls {
            if imp, ok := decl.derived_stmt.(^ast.Import_Decl); ok {
                kind, default_alias := stdlib_package(imp.relpath.text)
                if kind == .Invalid do continue
                binding := imp.name.text if imp.name.text != "" else default_alias
                if target := file.imports[binding]; target != nil && !target.stdlib_used {
                    diag_node(c, .E_IMPORT, target.stdlib_import, "standard library import '%s' requires a modelled call", target.name)
                    return
                }
            }
        }
    }
}
