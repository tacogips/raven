package ir

import "core:odin/ast"

@(private)
Collection_Owner :: struct {
    local, depth: int,
    span: Source_Span,
    live: bool,
}

@(private)
collection_direct :: proc(c: ^Ctx) -> bool {
    return c.advanced && c.fn != nil && c.cur_inst == nil && c.subst == nil && !c.m.refused
}

@(private)
collection_builtin :: proc(c: ^Ctx, ce: ^ast.Call_Expr, name: string) -> bool {
    if !collection_direct(c) || ce.ellipsis.text != "" {
        return false
    }
    id, ok := ast.unparen_expr(ce.expr).derived_expr.(^ast.Ident)
    if !ok || id.name != name || name in c.by_name {
        return false
    }
    _, shadowed := lookup_local(c.fn, name)
    return !shadowed
}

@(private)
collection_literal_int :: proc(e: ^ast.Expr) -> (i128, bool) {
    lit, ok := ast.unparen_expr(e).derived_expr.(^ast.Basic_Lit)
    if !ok || lit.tok.kind != .Integer {
        return 0, false
    }
    return parse_int_literal(lit.tok.text)
}

@(private)
collection_owner_kind :: proc(kind: Collection_Kind) -> bool {
    return kind == .Dynamic || kind == .Map
}

@(private)
collection_diag :: proc(kind: Collection_Kind) -> Diag_Code {
    switch kind {
    case .Dynamic: return .E_DYN_ARRAY
    case .Map: return .E_MAP
    case .View, .View_Record: return .E_SLICE_FIELD
    case .Bytes: return .E_STRING
    case .Union, .None: return .E_UNION
    }
    return .E_UNION
}

@(private)
collection_storage :: proc(c: ^Ctx, kind: Collection_Kind, count: int, elem: Type, key: Type, sp: Source_Span) -> Type {
    for layout in c.collections {
        if layout.kind == kind && layout.count == count && types_equal(layout.elem, elem) && types_equal(layout.key, key) {
            return layout.type
        }
    }
    count_fields := 3 if kind == .Map else 2
    fields, err := make([]Field_Decl, count_fields, c.m.alloc)
    if err != nil {
        c.m.refused = true
        return {}
    }
    values, ok := type_array(elem, count, c.m.alloc)
    if !ok {
        c.m.refused = true
        return {}
    }
    fields[0] = {"n", type_int(.U32), sp}
    fields[1] = {"items", values, sp}
    if kind == .Map {
        keys, key_ok := type_array(key, count, c.m.alloc)
        if !key_ok {
            c.m.refused = true
            return {}
        }
        fields[2] = {"keys", keys, sp}
    }
    return collection_register(c, Collection_Layout{kind = kind, count = count, elem = elem, key = key}, fields, sp)
}

@(private)
collection_make :: proc(c: ^Ctx, n: ^ast.Value_Decl, out: ^[dynamic]^Stmt, sp: Source_Span) -> bool {
    if !collection_direct(c) || len(n.names) != 1 || len(n.values) != 1 {
        return false
    }
    ce, ok := ast.unparen_expr(n.values[0]).derived_expr.(^ast.Call_Expr)
    if !ok || !collection_builtin(c, ce, "make") || len(ce.args) == 0 {
        return false
    }
    kind: Collection_Kind
    elem_node, key_node: ^ast.Expr
    count: i128
    shape_ok := false
    #partial switch t in ast.unparen_expr(ce.args[0]).derived_expr {
    case ^ast.Dynamic_Array_Type:
        if len(ce.args) == 2 {
            if lit, is_lit := collection_literal_int(ce.args[1]); !(is_lit && lit == 0) {
                return false
            }
        }
        kind = .Dynamic
        elem_node = t.elem
        if len(ce.args) == 3 && t.tag == nil {
            length, valid := collection_literal_int(ce.args[1])
            capacity, bounded := collection_literal_int(ce.args[2])
            count = capacity
            shape_ok = valid && bounded && length == 0
        }
    case ^ast.Map_Type:
        kind = .Map
        elem_node, key_node = t.value, t.key
        if len(ce.args) == 2 {
            count, shape_ok = collection_literal_int(ce.args[1])
        }
    case:
        return false
    }
    id, named := n.names[0].derived_expr.(^ast.Ident)
    if !shape_ok || count < 1 || count > 8 || n.type != nil || !named || id.name == "_" {
        diag(c, collection_diag(kind), sp, "bounded make requires a fresh named local and a literal capacity from 1 to 8 (dynamic arrays start at length zero)")
        return true
    }
    elem, elem_ok := resolve_type(c, elem_node, .Elem)
    key: Type
    if kind == .Map {
        key, _ = resolve_type(c, key_node, .Elem)
    }
    if !elem_ok || !collection_scalar(elem) || (kind == .Map && key.kind != .Int) {
        diag(c, collection_diag(kind), sp, "bounded storage requires scalar elements and fixed-width integer map keys")
        return true
    }
    t := collection_storage(c, kind, int(count), elem, key, sp)
    if t.kind == .Invalid {
        return true
    }
    init := zero_value(c, t, sp)
    local, declared := declare_local(c, n.names[0], intern(c, id.name), t)
    if declared && !is_invalid(init) && push_stmt(c, out, sp, Local_Decl{local, init}) {
        if _, err := append(&c.fn.collection_owners, Collection_Owner{local, len(c.fn.scopes), sp, true}); err != nil {
            c.m.refused = true
        }
    }
    return true
}

@(private)
collection_local :: proc(c: ^Ctx, e: ^ast.Expr) -> (Local, Collection_Layout, bool) {
    if !collection_direct(c) {
        return {}, {}, false
    }
    id, ok := ast.unparen_expr(e).derived_expr.(^ast.Ident)
    if !ok {
        return {}, {}, false
    }
    slot, found := lookup_local(c.fn, id.name)
    if !found || slot < 0 {
        return {}, {}, false
    }
    l := c.m.procs[c.fn.pi].locals[slot]
    layout := collection_layout(c, l.type)
    return l, layout, collection_owner_kind(layout.kind)
}

@(private)
collection_owner_ref :: proc(c: ^Ctx, l: Local, layout: Collection_Layout, sp: Source_Span) -> ^Expr {
    for owner in c.fn.collection_owners {
        if owner.local == l.id && owner.live {
            return new_expr(c, sp, l.type, Local_Ref{l.id, l.name})
        }
    }
    diag(c, collection_diag(layout.kind), sp, "bounded collection used after delete")
    return invalid_expr(c, sp)
}

@(private)
collection_scope_exit :: proc(c: ^Ctx, depth: int) {
    if c.m.refused {
        return
    }
    for &owner in c.fn.collection_owners {
        if owner.live && owner.depth == depth {
            kind := collection_layout(c, c.m.procs[c.fn.pi].locals[owner.local].type).kind
            diag(c, collection_diag(kind), owner.span, "bounded collection needs delete in the same straight-line scope")
            owner.live = false
        }
    }
}

@(private)
collection_live_count :: proc(c: ^Ctx) -> int {
    count := 0
    for owner in c.fn.collection_owners {
        if owner.live {
            count += 1
        }
    }
    return count
}

@(private)
collection_exit_allowed :: proc(c: ^Ctx, sp: Source_Span) -> bool {
    if collection_live_count(c) != 0 {
        diag(c, .E_HEAP_ALLOC, sp, "scope exit could bypass bounded collection cleanup")
        return false
    }
    return true
}

@(private)
collection_update :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, dest: ^Expr, field: int, index, value: ^Expr, sp: Source_Span) {
    if is_invalid(dest) || is_invalid(value) || c.m.refused {
        return
    }
    local := dest.node.(Local_Ref).id
    f := find_struct(c.m, dest.type.name).fields[field]
    path, err := make([]Place_Step, 1 if index == nil else 2, c.m.alloc)
    if err != nil {
        c.m.refused = true
        return
    }
    path[0] = Place_Step{kind = .Field, field = f.name, span = sp}
    t := f.type
    if index != nil {
        path[1] = Place_Step{kind = .Index, index = index, guards = {.Index_Bounds}, span = sp}
        t = f.type.elem^
    }
    push_stmt(c, out, sp, Assign{Place{root = .Local, local = local, path = path, type = t}, value})
}

@(private)
collection_at :: proc(c: ^Ctx, base, index: ^Expr, sp: Source_Span) -> ^Expr {
    if c.m.refused || is_invalid(base) || is_invalid(index) {
        return invalid_expr(c, sp)
    }
    return new_expr(c, sp, base.type.elem^, Index_Read{base, index, {.Index_Bounds}})
}

@(private)
collection_length :: proc(c: ^Ctx, base: ^Expr, sp: Source_Span) -> ^Expr {
    return new_expr(c, sp, type_int(.U32), Len_Expr{base, {.Len_Range}})
}

@(private)
collection_live_items :: proc(c: ^Ctx, base: ^Expr, sp: Source_Span) -> ^Expr {
    if is_invalid(base) {
        return base
    }
    length := collection_field(c, base, 0, sp)
    data := collection_field(c, base, 1, sp)
    if c.m.refused || is_invalid(data) {
        return invalid_expr(c, sp)
    }
    t, ok := type_slice(data.type.elem^, c.m.alloc)
    if !ok {
        return refused_expr(c, sp)
    }
    return new_expr(c, sp, t, Slice_Expr{data, nil, length, {.Slice_Bounds}})
}
