package ir

@(private)
Param_Projection :: struct {
    local: int,
    path: []Field_Decl, // lifetime: load scratch owns the path
}

@(private)
register_promotions :: proc(c: ^Ctx, name: string, fields: []Field_Decl, embedded: []int) -> bool {
    paths := make(map[string][]Field_Decl, context.temp_allocator)
    if c.m.refused do return false
    for id in embedded {
        field := fields[id]
        sd := find_struct(c.m, field.type.name)
        for i in 0 ..< len(sd.fields) {
            if !add_promotion(c, &paths, fields, field, sd.fields[i:i+1]) do return false
        }
        for _, path in c.promotions[sd.name] {
            if !add_promotion(c, &paths, fields, field, path) do return false
        }
    }
    if c.promotions == nil {
        c.promotions = make(map[string]map[string][]Field_Decl, context.temp_allocator)
        if c.m.refused do return false
    }
    c.promotions[name] = paths
    if name not_in c.promotions {
        c.m.rejected = true
        return false
    }
    return true
}

@(private = "file")
add_promotion :: proc(c: ^Ctx, paths: ^map[string][]Field_Decl, direct: []Field_Decl, via: Field_Decl, tail: []Field_Decl) -> bool {
    name := tail[len(tail) - 1].name
    if name in paths^ || struct_field_index(&Struct_Decl{fields = direct}, name) >= 0 {
        diag(c, .E_USING, via.span, "embedded field '%s' creates a competing path to '%s'", via.name, name)
        return false
    }
    path, err := make([]Field_Decl, 1 + len(tail), context.temp_allocator)
    if err != nil {
        c.m.rejected = true
        return false
    }
    path[0] = via
    copy(path[1:], tail)
    paths^[name] = path
    if name not_in paths^ {
        c.m.rejected = true
        return false
    }
    return true
}

@(private)
bind_param_promotions :: proc(c: ^Ctx, e: ^Entry, pd: ^Proc_Decl) -> bool {
    if len(e.using_params) == 0 do return true
    promoted := make(map[string]Param_Projection, context.temp_allocator)
    if c.m.refused do return false
    for id in e.using_params {
        src := find_struct(c.m, pd.locals[id].type.name)
        for i in 0 ..< len(src.fields) {
            if !add_param_projection(c, &promoted, pd.span, id, src.fields[i:i+1]) do return false
        }
        for _, path in c.promotions[src.name] {
            if !add_param_projection(c, &promoted, pd.span, id, path) do return false
        }
    }
    c.fn.promoted = promoted
    return true
}

@(private = "file")
add_param_projection :: proc(c: ^Ctx, promoted: ^map[string]Param_Projection, span: Source_Span, id: int, path: []Field_Decl) -> bool {
    name := path[len(path) - 1].name
    if _, found := lookup_local(c.fn, name); found || name in promoted^ || is_reserved_name(name) {
        diag(c, .E_USING, span, "using parameter creates a competing binding for '%s'", name)
        return false
    }
    promoted^[name] = Param_Projection{id, path}
    if name not_in promoted^ {
        c.m.rejected = true
        return false
    }
    return true
}

@(private)
promoted_field :: proc(c: ^Ctx, structure, name: string) -> ([]Field_Decl, bool) {
    paths, found := c.promotions[structure]
    if !found do return nil, false
    path, promoted := paths[name]
    return path, promoted
}

@(private)
project_fields :: proc(c: ^Ctx, source: ^Expr, path: []Field_Decl, span: Source_Span) -> ^Expr {
    // lifetime: every new Field_Read and its base are owned by the module arena.
    base := source
    for field in path {
        base = new_expr(c, span, field.type, Field_Read{base, field.name})
        if is_invalid(base) do return base
    }
    return base
}

@(private)
project_place :: proc(c: ^Ctx, source: Place, fields: []Field_Decl, span: Source_Span) -> (Place, bool) {
    path, err := make([]Place_Step, len(source.path) + len(fields))
    if err != nil {
        c.m.rejected = true
        return {}, false
    }
    copy(path, source.path)
    for field, i in fields do path[len(source.path) + i] = Place_Step{kind = .Field, field = field.name, span = span}
    return Place{root = source.root, local = source.local, path = path, type = fields[len(fields) - 1].type}, true
}
