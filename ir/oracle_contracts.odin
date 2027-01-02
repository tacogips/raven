package ir

import "core:odin/ast"
import "core:strings"

@(private)
oracle_choice_name :: proc(name: string) -> bool {
    return name == "rvnFailed" || name == "rvnDecoded" || name == "rvnIsBool" ||
           name == "rvnBool" || name == "rvnSize"
}

@(private)
oracle_site :: proc(c: ^Ctx, sp: Source_Span, kind: Obligation_Kind, type: Type) {
    pd := &c.m.procs[c.fn.pi] // lifetime: module owns the reserved procedure table
    pd.oracle_sites.allocator = c.m.alloc
    if _, err := append(&pd.oracle_sites, Obligation{pd.name, kind, sp, type}); err != nil {
        c.m.refused = true
    }
    c.m.value_extensions = true
}

@(private)
oracle_has_sites :: proc(m: ^Module) -> bool {
    for &p in m.procs {
        if len(p.oracle_sites) != 0 do return true
    }
    return false
}

@(private)
oracle_type :: proc(c: ^Ctx, type: Type, bytes, zero_enum: bool) -> bool {
    #partial switch type.kind {
    case .Bool:
        return true
    case .Int:
        return !zero_enum || (type.nominal != "int" && type.nominal != "uint")
    case .Enum:
        ed := find_enum(c.m, type.name) // lifetime: module owns enum metadata
        if ed == nil do return false
        if !zero_enum do return true
        fixed := false
        for entry in c.entries {
            if entry.name == type.name {
                if enumeration, ok := declaration_type(entry).derived_expr.(^ast.Enum_Type); ok &&
                   enumeration.base_type != nil {
                    prior := activate_package_file(c, entry.file)
                    backing, valid := resolve_type(c, enumeration.base_type, .Local)
                    restore_package_scope(c, prior)
                    fixed = valid && backing.kind == .Int && backing.nominal != "int" && backing.nominal != "uint"
                }
                break
            }
        }
        if !fixed do return false
        for member in ed.members {
            if member.value == 0 do return true
        }
        return false
    case .Array:
        return oracle_type(c, type.elem^, bytes, zero_enum)
    case .Struct:
        layout := collection_layout(c, type)
        if layout.kind != .None do return bytes && layout.kind == .Bytes
        if strings.has_prefix(type.name, PTR_PREFIX) do return false
        sd := find_struct(c.m, type.name) // lifetime: module owns field metadata
        if sd == nil do return false
        for field in sd.fields {
            if !oracle_type(c, field.type, bytes, zero_enum) do return false
        }
        return true
    }
    return false
}

@(private)
oracle_check_edges :: proc(c: ^Ctx) {
    for input in c.oracle_inputs do walk_expr(input, c, oracle_check_input_call)
    for &p in c.m.procs {
        for call in p.callees {
            callee := find_proc(c.m, call.callee) // lifetime: module owns the procedure table
            if callee != nil && callee.oracle_arity != 0 {
                diag(c, .E_UNSUPPORTED_SYNTAX, call.span, "JSON oracle entry '%s' cannot be called by translated code", callee.name)
            }
        }
        if p.oracle_arity == 0 do continue
        for mode in p.param_modes {
            if mode != .Value && mode != .Shared_Slice {
                diag(c, .E_BORROW_ESCAPE, p.span, "JSON oracle entries require value parameters and read-only slices")
                break
            }
        }
        if len(p.borrows) != 0 {
            diag(c, .E_BORROW_ESCAPE, p.borrows[0].span, "JSON oracle entries do not support scoped pointer borrows")
        }
    }
}

@(private)
oracle_address_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    if node == nil do return nil
    if unary, ok := node.derived.(^ast.Unary_Expr); ok && unary.op.kind == .And {
        found := cast(^bool)v.data // lifetime: synchronous argument scan owns the flag
        found^ = true
        return nil
    }
    return v
}

@(private)
oracle_argument :: proc(c: ^Ctx, arg: ^ast.Expr) -> ^Expr {
    addressed := false
    visitor := ast.Visitor{oracle_address_visit, &addressed}
    ast.walk(&visitor, arg)
    if addressed {
        diag_node(c, .E_BORROW_ESCAPE, arg, "library contract inputs cannot take a mutable address")
        return invalid_expr(c, node_span(c, arg))
    }
    expr := lower_expr(c, arg, {})
    if is_invalid(expr) do return expr
    if is_untyped(expr) do expr = coerce(c, expr, word_type(c, "int", expr.span))
    c.oracle_inputs.allocator = c.entries.allocator
    if _, err := append(&c.oracle_inputs, expr); err != nil do return refused_expr(c, expr.span)
    return expr
}

@(private)
oracle_check_input_call :: proc(expr: ^Expr, data: rawptr) {
    if call, ok := expr.node.(Call); ok {
        c := cast(^Ctx)data // lifetime: the syntax arena owns the active frontend
        callee := find_proc(c.m, call.callee) // lifetime: module owns the reserved procedure table
        if callee == nil do return
        for mode in callee.param_modes {
            if mode == .Mut_Slice {
                diag(c, .E_BORROW_ESCAPE, expr.span, "library contract argument calls must preserve caller storage")
                return
            }
        }
    }
}
