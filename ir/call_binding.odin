package ir

import "core:odin/ast"

@(private)
is_contextless :: proc(cc: string) -> bool {
    return cc == "\"contextless\"" || cc == "`contextless`"
}

@(private)
resolve_value_param :: proc(c: ^Ctx, f: ^ast.Field) -> (t: Type, default_value: ^Expr, ok: bool) {
    if f.type != nil {
        t, ok = resolve_type(c, f.type, .Param)
        if !ok do return {}, nil, false
    }
    if f.default_value == nil do return t, nil, true
    saved, const_saved := c.fn, c.const_ctx
    c.fn, c.const_ctx = nil, true
    defer c.fn, c.const_ctx = saved, const_saved
    v := lower_expr(c, f.default_value, t)
    if is_invalid(v) do return {}, nil, false
    if f.type == nil {
        t = v.type
        if is_untyped(v) do t = word_type(c, "int", v.span)
    }
    v = fold_literal(c, coerce(c, v, t))
    return t, v, !is_invalid(v)
}

@(private)
store_default :: proc(c: ^Ctx, entry: ^Entry, index: int, value: ^Expr) -> bool {
    c.m.value_extensions = true
    entry.defaults.allocator = context.temp_allocator
    for len(entry.defaults) <= index {
        if _, err := append(&entry.defaults, nil); err != nil {
            c.m.rejected = true
            return false
        }
    }
    entry.defaults[index] = value
    return true
}

@(private)
has_slice_param :: proc(pd: ^Proc_Decl) -> bool {
    for i in 0 ..< pd.param_count {
        if pd.locals[i].type.kind == .Slice do return true
    }
    return false
}

@(private)
has_named_args :: proc(args: []^ast.Expr) -> bool {
    for a in args {
        if _, named := a.derived_expr.(^ast.Field_Value); named do return true
    }
    return false
}

@(private)
bind_value_args :: proc(c: ^Ctx, args: []^ast.Expr, pd: ^Proc_Decl, call: ^ast.Node) -> ([]^Expr, bool) {
    if len(args) > pd.param_count {
        diag_node(c, .E_ARITY, call, "'%s' takes at most %d arguments", pd.name, pd.param_count)
        return nil, false
    }
    c.m.value_extensions = true
    bound, err := make([]^Expr, pd.param_count)
    if err != nil {
        c.m.rejected = true
        return nil, false
    }
    seen_named, reordered: bool
    previous := -1
    for arg, i in args {
        slot := i
        value := arg
        if named, is_named := arg.derived_expr.(^ast.Field_Value); is_named {
            seen_named = true
            slot = -1
            if id, is_id := named.field.derived_expr.(^ast.Ident); is_id && id.name != "_" {
                for j in 0 ..< pd.param_count {
                    if pd.locals[j].name == id.name {
                        slot = j
                        break
                    }
                }
            }
            if slot < 0 {
                diag_node(c, .E_ARITY, named.field, "unknown argument name for '%s'", pd.name)
                return nil, false
            }
            value = named.value
        } else if seen_named {
            diag_node(c, .E_ARITY, arg, "a positional argument cannot follow a named one")
            return nil, false
        }
        if bound[slot] != nil {
            diag_node(c, .E_ARITY, arg, "argument '%s' was supplied more than once", pd.locals[slot].name)
            return nil, false
        }
        reordered ||= slot < previous
        previous = slot
        t := pd.locals[slot].type
        bound[slot] = coerce(c, lower_expr(c, value, t), t)
        if is_invalid(bound[slot]) do return nil, false
    }
    if reordered {
        for arg in bound {
            if arg != nil && !reorderable_argument(arg) {
                diag_node(c, .E_ARITY, call, "reordered named arguments must be total value expressions")
                return nil, false
            }
        }
    }
    entry := c.by_name[pd.name]
    for &arg, i in bound {
        if arg != nil do continue
        if entry != nil && i < len(entry.defaults) && entry.defaults[i] != nil {
            arg = entry.defaults[i]
        } else {
            diag_node(c, .E_ARITY, call, "missing argument '%s' for '%s'", pd.locals[i].name, pd.name)
            return nil, false
        }
    }
    return bound, true
}

// Reordering is safe for reads and total expressions with no calls or guards.
@(private = "file")
reorderable_argument :: proc(e: ^Expr) -> bool {
    #partial switch n in e.node {
    case Int_Lit, Bool_Lit, Enum_Lit, Const_Ref, Local_Ref, State_Read:
        return true
    case Field_Read:
        return reorderable_argument(n.base)
    case Cast:
        return reorderable_argument(n.operand)
    case Unary:
        return n.mode == .Wrap && reorderable_argument(n.operand)
    case Binary:
        return n.mode == .Wrap && n.guards == {} && reorderable_argument(n.left) && reorderable_argument(n.right)
    }
    return false
}
