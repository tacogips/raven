package ir

import "core:odin/ast"

@(private)
collection_is_short_assertion :: proc(n: ^ast.Type_Assertion) -> bool {
    if n.type == nil {
        return true
    }
    if op, ok := n.type.derived_expr.(^ast.Unary_Expr); ok {
        return op.op.kind == .Question && op.expr == nil
    }
    return false
}

@(private)
collection_optional :: proc(c: ^Ctx, source: ^ast.Expr, out: ^[dynamic]^Stmt) -> (value, present: ^Expr, kind: Collection_Kind) {
    #partial switch n in ast.unparen_expr(source).derived_expr {
    case ^ast.Type_Assertion:
        value, present = collection_assertion(c, n, out)
        return value, present, .Union
    case ^ast.Index_Expr:
        if v, p, ok := collection_map_lookup(c, n, out); ok {
            return v, p, .Map
        }
    }
    return nil, nil, .None
}

@(private)
collection_pair :: proc(c: ^Ctx, n: ^ast.Value_Decl, out: ^[dynamic]^Stmt, sp: Source_Span) -> bool {
    if !collection_direct(c) || len(n.names) != 2 || len(n.values) != 1 || n.type != nil {
        return false
    }
    value, present, kind := collection_optional(c, n.values[0], out)
    if kind == .None {
        return false
    }
    if is_invalid(value) {
        return true
    }
    bindings := [2]^Expr{value, present}
    for e, i in n.names {
        id, ok := e.derived_expr.(^ast.Ident)
        if !ok {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, e, "optional result requires fresh local bindings")
            return true
        }
        if id.name != "_" {
            if local, declared := declare_local(c, e, intern(c, id.name), bindings[i].type); declared {
                push_stmt(c, out, sp, Local_Decl{local, bindings[i]})
            }
        }
    }
    return true
}

@(private)
collection_or :: proc(c: ^Ctx, left, fallback: ^ast.Expr, out: ^[dynamic]^Stmt, sp: Source_Span) -> ^Expr {
    value, present, kind := collection_optional(c, left, out)
    if kind == .None {
        diag(c, .E_UNSUPPORTED_SYNTAX, sp, "optional operator requires a union assertion or bounded map lookup")
        return invalid_expr(c, sp)
    }
    if is_invalid(value) {
        return value
    }
    miss: [dynamic]^Stmt
    if fallback == nil {
        // lifetime: c.m owns the procedure table. No procedure is inserted here.
        pd := &c.m.procs[c.fn.pi]
        if !pd.has_result || pd.result.kind != .Bool {
            diag(c, .E_UNSUPPORTED_SYNTAX, sp, "or_return requires a bool procedure result")
            return invalid_expr(c, sp)
        }
        live := collection_live_count(c)
        if live != 0 && (kind != .Map || live != 1) {
            diag(c, .E_HEAP_ALLOC, sp, "or_return may only bypass cleanup of a single live map")
            return invalid_expr(c, sp)
        }
        c.m.collection_call_arena ||= live != 0
        push_stmt(c, &miss, sp, Return_Stmt{collection_bool(c, false, sp)})
        push_stmt(c, out, sp, If_Stmt{present, nil, miss[:]})
        return value
    }
    // Evaluate the fallback in the miss arm. Any faults there are conditional.
    rhs := coerce(c, lower_expr(c, fallback, value.type), value.type)
    if is_invalid(rhs) {
        return rhs
    }
    result := collection_tmp(c, out, value, sp)
    collection_store(c, &miss, result, rhs, sp)
    push_stmt(c, out, sp, If_Stmt{present, nil, miss[:]})
    return result
}
