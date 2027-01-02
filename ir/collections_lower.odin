package ir

import "core:odin/ast"

@(private)
collection_protect :: proc(c: ^Ctx, id: int, kind: Collection_Kind) {
    if c.fn.collection_protected == nil {
        c.fn.collection_protected = make(map[int]Collection_Kind, context.temp_allocator)
    }
    c.fn.collection_protected[id] = kind
    if id not_in c.fn.collection_protected {
        c.m.refused = true
    }
}

// Only statement operands may produce a prelude. Scalar recursion proceeds through lower_expr.
@(private)
collection_operand :: proc(c: ^Ctx, source: ^ast.Expr, hint: Type, out: ^[dynamic]^Stmt, initializer := false) -> ^Expr {
    if collection_direct(c) {
        x := ast.unparen_expr(source)
        if value, handled := collection_mutation(c, x, out, true); handled {
            return value
        }
        #partial switch n in x.derived_expr {
        case ^ast.Index_Expr:
            if value, _, ok := collection_map_lookup(c, n, out); ok {
                return value
            }
        case ^ast.Type_Assertion:
            value, present := collection_assertion(c, n, out)
            if !is_invalid(value) {
                sp := node_span(c, n)
                collection_tmp(c, out, collection_guard(c, .RequireTag, present, sp), sp)
            }
            return value
        case ^ast.Slice_Expr:
            if _, owned := collection_sequence(c, n.expr); !owned {
                base := lower_expr(c, n.expr, {})
                if is_invalid(base) {
                    return base
                }
                if collection_layout(c, base.type).kind == .Bytes {
                    base = collection_tmp(c, out, base, node_span(c, n.expr))
                    return collection_snapshot(c, collection_live_items(c, base, node_span(c, n)), n, base.type, out, node_span(c, n))
                }
            }
        case ^ast.Comp_Lit:
            if value := collection_view_literal(c, n, hint, out, node_span(c, n)); value != nil {
                return value
            }
        case ^ast.Or_Else_Expr:
            if initializer {
                return collection_or(c, n.x, n.y, out, node_span(c, n))
            }
        case ^ast.Or_Return_Expr:
            if initializer {
                return collection_or(c, n.expr, nil, out, node_span(c, n))
            }
        }
    }
    return lower_expr(c, source, hint)
}

@(private)
collection_mutation :: proc(c: ^Ctx, source: ^ast.Expr, out: ^[dynamic]^Stmt, want_result: bool) -> (result: ^Expr, handled: bool) {
    if !collection_direct(c) {
        return nil, false
    }
    ce, call := ast.unparen_expr(source).derived_expr.(^ast.Call_Expr)
    if !call || len(ce.args) == 0 {
        return nil, false
    }
    id, direct := ast.unparen_expr(ce.expr).derived_expr.(^ast.Ident)
    if !direct || !collection_builtin(c, ce, id.name) {
        return nil, false
    }
    sp := node_span(c, ce)
    operand := ce.args[0]
    if id.name != "delete" {
        addr, is_addr := ast.unparen_expr(operand).derived_expr.(^ast.Unary_Expr)
        if !is_addr || addr.op.kind != .And {
            return nil, false
        }
        operand = addr.expr
    }
    loc, layout, owned := collection_local(c, operand)
    if !owned {
        return nil, false
    }
    dest := collection_owner_ref(c, loc, layout, sp)
    if is_invalid(dest) {
        return dest, true
    }
    if !want_result {
        switch id.name {
        case "delete":
            if len(ce.args) == 1 {
                for &owner in c.fn.collection_owners {
                    if owner.local == loc.id {
                        if len(c.fn.scopes) != owner.depth {
                            diag(c, collection_diag(layout.kind), sp, "delete must be in the same straight-line scope as make")
                        } else {
                            owner.live = false
                        }
                        return nil, true
                    }
                }
            }
        case "clear":
            if len(ce.args) == 1 {
                collection_store(c, out, dest, zero_value(c, dest.type, sp), sp)
                return nil, true
            }
        case "append":
            if layout.kind == .Dynamic && len(ce.args) == 2 {
                collection_array_append(c, dest, layout, ce.args[1], out, sp)
                return nil, true
            }
        case "ordered_remove", "unordered_remove":
            if layout.kind == .Dynamic && len(ce.args) == 2 {
                collection_array_remove(c, dest, layout, ce.args[1], id.name == "ordered_remove", out, sp)
                return nil, true
            }
        case "delete_key":
            if layout.kind == .Map && len(ce.args) == 2 {
                collection_map_delete(c, dest, layout, ce.args[1], out, sp)
                return nil, true
            }
        }
    } else if id.name == "pop" && layout.kind == .Dynamic && len(ce.args) == 1 {
        return collection_array_remove(c, dest, layout, nil, false, out, sp), true
    }
    diag(c, collection_diag(layout.kind), sp, "unsupported operation or argument count for bounded collection: %s", id.name)
    return invalid_expr(c, sp), true
}

@(private)
collection_index_assign :: proc(c: ^Ctx, n: ^ast.Assign_Stmt, out: ^[dynamic]^Stmt, sp: Source_Span) -> bool {
    ix, ok := ast.unparen_expr(n.lhs[0]).derived_expr.(^ast.Index_Expr)
    if !ok {
        return false
    }
    loc, layout, owned := collection_local(c, ix.expr)
    if !owned {
        return false
    }
    if n.op.kind != .Eq {
        diag(c, collection_diag(layout.kind), sp, "bounded collection elements require a simple assignment")
        return true
    }
    dest := collection_owner_ref(c, loc, layout, sp)
    if is_invalid(dest) {
        return true
    }
    index: ^Expr
    if layout.kind == .Map {
        index = coerce(c, lower_expr(c, ix.index, layout.key), layout.key)
    } else {
        index = collection_index_operand(c, ix.index)
    }
    index = collection_tmp(c, out, index, sp)
    if is_invalid(index) {
        return true
    }
    if layout.kind == .Map {
        value := collection_tmp(c, out, coerce(c, lower_expr(c, n.rhs[0], layout.elem), layout.elem), sp)
        if !is_invalid(value) {
            collection_map_insert(c, dest, layout, index, value, out, sp)
        }
    } else {
        slot := collection_index_check(c, index, collection_field(c, dest, 0, sp), out, sp)
        value := coerce(c, lower_expr(c, n.rhs[0], layout.elem), layout.elem)
        collection_update(c, out, dest, 1, slot, value, sp)
    }
    return true
}
