package ir

import "core:odin/ast"

@(private)
collection_slice_cap :: proc(c: ^Ctx) {
    entry, marked := c.by_name["RAVEN_SLICE_CAP"]
    if !marked || !c.advanced {
        return
    }
    ce, ok := ast.unparen_expr(entry.vd.values[0]).derived_expr.(^ast.Call_Expr)
    if ok && len(ce.args) == 1 && entry.vd.type == nil {
        if id, named := ce.expr.derived_expr.(^ast.Ident); named && id.name == "u32" {
            n, literal := collection_literal_int(ce.args[0])
            if literal && n >= 1 && n <= 8 {
                c.collection_slice_capacity = int(n)
                return
            }
        }
    }
}

@(private)
collection_field_type :: proc(c: ^Ctx, source: ^ast.Expr) -> (Type, bool) {
    if c.collection_slice_capacity != 0 && c.subst == nil {
        if a, ok := ast.unparen_expr(source).derived_expr.(^ast.Array_Type); ok && a.len == nil {
            elem, valid := resolve_type(c, a.elem, .Elem)
            if !valid {
                return {}, false
            }
            sp := node_span(c, source)
            if !collection_scalar(elem) {
                diag(c, .E_SLICE_FIELD, sp, "slice snapshots require bool or fixed-width integer elements")
                return {}, false
            }
            t := collection_storage(c, .View, c.collection_slice_capacity, elem, {}, sp)
            return t, t.kind != .Invalid
        }
    }
    return resolve_type(c, source, .Field)
}

@(private)
collection_snapshot_owner :: proc(c: ^Ctx, slice: ^ast.Slice_Expr, layout: Collection_Layout, out: ^[dynamic]^Stmt, sp: Source_Span) -> ^Expr {
    id, named := ast.unparen_expr(slice.expr).derived_expr.(^ast.Ident)
    local, found := 0, false
    if named {
        scope := c.fn.scopes[len(c.fn.scopes) - 1]
        local, found = scope[id.name]
    }
    if !found || local < 0 {
        diag(c, .E_SLICE_FIELD, sp, "a slice field needs a fixed array owner in the same lexical scope")
        return invalid_expr(c, sp)
    }
    // lifetime: the module owns the procedure and its borrow table.
    pd := &c.m.procs[c.fn.pi]
    l := pd.locals[local]
    if l.is_param || c.fn.ptrs[local] || l.type.kind != .Array || l.type.array_len > layout.count ||
       !types_equal(l.type.elem^, layout.elem) {
        diag(c, .E_SLICE_FIELD, sp, "slice field owner must be a local fixed array whose elements fit the snapshot")
        return invalid_expr(c, sp)
    }
    for borrow in pd.borrows {
        if borrow.source.root == .Local && borrow.source.local == local {
            diag(c, .E_SLICE_FIELD, sp, "slice field owner has a prior borrow")
            return invalid_expr(c, sp)
        }
    }
    collection_protect(c, local, .View)
    ref := new_expr(c, sp, l.type, Local_Ref{local, l.name})
    return collection_snapshot(c, ref, slice, layout.type, out, sp)
}

@(private)
collection_view_literal :: proc(c: ^Ctx, n: ^ast.Comp_Lit, hint: Type, out: ^[dynamic]^Stmt, sp: Source_Span) -> ^Expr {
    t := hint
    if n.type != nil {
        if id, ok := ast.unparen_expr(n.type).derived_expr.(^ast.Ident); ok {
            if entry, found := c.by_name[id.name]; found && entry.kind == .Struct {
                t = Type{kind = .Struct, name = entry.name}
            }
        }
    }
    if collection_layout(c, t).kind != .View_Record {
        return nil
    }
    // lifetime: field slice is owned by c.m. No field table changes during body lowering.
    fields := find_struct(c.m, t.name).fields
    if len(n.elems) != len(fields) {
        diag(c, .E_SLICE_FIELD, sp, "a slice snapshot record requires a full literal")
        return invalid_expr(c, sp)
    }
    values, err := make([]Field_Init, len(fields), c.m.alloc)
    if err != nil {
        return refused_expr(c, sp)
    }
    for item in n.elems {
        fv, named := item.derived_expr.(^ast.Field_Value)
        if !named {
            diag_node(c, .E_SLICE_FIELD, item, "snapshot fields must be named in the literal")
            return invalid_expr(c, sp)
        }
        id, ok := fv.field.derived_expr.(^ast.Ident)
        if !ok {
            diag_node(c, .E_SLICE_FIELD, fv.field, "invalid snapshot field")
            return invalid_expr(c, sp)
        }
        idx := struct_field_index(find_struct(c.m, t.name), id.name)
        if idx < 0 || values[idx].value != nil {
            diag_node(c, .E_SLICE_FIELD, fv.field, "unknown or repeated snapshot field")
            return invalid_expr(c, sp)
        }
        layout := collection_layout(c, fields[idx].type)
        value: ^Expr
        if layout.kind == .View {
            slice, sliced := ast.unparen_expr(fv.value).derived_expr.(^ast.Slice_Expr)
            if !sliced {
                diag_node(c, .E_SLICE_FIELD, fv.value, "slice field requires a slice of a local fixed array")
                return invalid_expr(c, sp)
            }
            value = collection_snapshot_owner(c, slice, layout, out, node_span(c, fv.value))
        } else {
            value = collection_tmp(c, out, coerce(c, lower_expr(c, fv.value, fields[idx].type), fields[idx].type), sp)
        }
        if is_invalid(value) {
            return value
        }
        values[idx] = {fields[idx].name, value}
    }
    return new_expr(c, sp, t, Struct_Lit{fields = values})
}

@(private)
collection_field_source :: proc(c: ^Ctx, source: ^ast.Expr) -> (value: ^Expr, kind: Collection_Kind) {
    if !collection_direct(c) {
        return nil, .None
    }
    sel, selected := ast.unparen_expr(source).derived_expr.(^ast.Selector_Expr)
    if !selected || sel.op.kind != .Period {
        return nil, .None
    }
    id, named := ast.unparen_expr(sel.expr).derived_expr.(^ast.Ident)
    if !named {
        return nil, .None
    }
    local, found := lookup_local(c.fn, id.name)
    if !found || local < 0 {
        return nil, .None
    }
    l := c.m.procs[c.fn.pi].locals[local]
    if collection_layout(c, l.type).kind != .View_Record {
        return nil, .None
    }
    unshadowed_package_alias(c, sel) // records a proven local shadow for the import audit
    sp := node_span(c, source)
    // lifetime: the module owns the snapshot record field table.
    sd := find_struct(c.m, l.type.name)
    idx := struct_field_index(sd, sel.field.name)
    if idx < 0 {
        diag_node(c, .E_UNKNOWN_FIELD, sel.field, "unknown snapshot record field")
        return invalid_expr(c, sp), .View_Record
    }
    ref := new_expr(c, sp, l.type, Local_Ref{l.id, l.name})
    return collection_field(c, ref, idx, sp), collection_layout(c, sd.fields[idx].type).kind
}

@(private)
collection_field_view :: proc(c: ^Ctx, source: ^ast.Expr) -> ^Expr {
    if field, kind := collection_field_source(c, source); field != nil && kind == .View {
        return collection_live_items(c, field, node_span(c, source))
    }
    return nil
}
