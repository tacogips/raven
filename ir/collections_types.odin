package ir

import "core:fmt"

@(private)
COLLECTION_HIDDEN_BINDING :: -2

// Nine scalar element types, eight integer key types and eight capacities.
// Views share the one package bound, while unions and snapshot records are
// already included in the declaration count reserved by the frontend.
@(private)
COLLECTION_EXTRA_LAYOUTS :: 8 * (9 + 8 * 9) + 9 + 1

@(private)
Collection_Kind :: enum { None, Union, Bytes, Dynamic, Map, View, View_Record }

@(private)
Collection_Layout :: struct {
    kind: Collection_Kind,
    type: Type,
    count: int,
    elem, key: Type,
    nilable: bool,
}

@(private)
collection_layout :: proc(c: ^Ctx, t: Type) -> Collection_Layout {
    if t.kind == .Struct {
        for layout in c.collections {
            if layout.type.name == t.name {
                return layout
            }
        }
    }
    return {}
}

// The layout descriptor lives in load scratch. Its fields belong to the module.
@(private)
collection_register :: proc(c: ^Ctx, layout: Collection_Layout, fields: []Field_Decl, sp: Source_Span) -> Type {
    item := layout
    if item.type.name == "" {
        for {
            c.collection_sequence += 1
            name := fmt.tprintf("_raven_value_%d", c.collection_sequence)
            if name not_in c.by_name {
                item.type = Type{kind = .Struct, name = intern(c, name)}
                break
            }
        }
    }
    if _, err := append(&c.collections, item); err != nil {
        c.m.refused = true
        return {}
    }
    if _, err := append(&c.m.structs, Struct_Decl{name = item.type.name, span = sp, fields = fields}); err != nil {
        c.m.refused = true
        return {}
    }
    c.m.has_bounded_values = true
    if item.kind == .Union {
        c.m.union_span = sp
        c.m.has_unions = true
    }
    return item.type
}

@(private)
collection_scalar :: proc(t: Type) -> bool {
    return t.kind == .Int || t.kind == .Bool
}

@(private)
collection_field :: proc(c: ^Ctx, base: ^Expr, offset: int, sp: Source_Span) -> ^Expr {
    if is_invalid(base) || c.m.refused {
        return invalid_expr(c, sp)
    }
    // lifetime: the module owns the field table and interned field names.
    field := find_struct(c.m, base.type.name).fields[offset]
    return new_expr(c, sp, field.type, Field_Read{base, field.name})
}

@(private)
collection_int :: proc(c: ^Ctx, kind: Int_Kind, value: i128, sp: Source_Span) -> ^Expr {
    return new_expr(c, sp, type_int(kind), Int_Lit{value})
}

@(private)
collection_tmp :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, value: ^Expr, sp: Source_Span) -> ^Expr {
    if is_invalid(value) || c.m.refused {
        return invalid_expr(c, sp)
    }
    // lifetime: the module owns the procedure and its local table.
    pd := &c.m.procs[c.fn.pi]
    id := len(pd.locals)
    // Temporary IDs are never installed in a source scope. Backends uniquify local names.
    name := "_raven_collection"
    if _, err := append(&pd.locals, Local{id, name, value.type, false, false}); err != nil {
        return refused_expr(c, sp)
    }
    if !push_stmt(c, out, sp, Local_Decl{id, value}) {
        return refused_expr(c, sp)
    }
    return new_expr(c, sp, value.type, Local_Ref{id, name})
}

@(private)
collection_bool :: proc(c: ^Ctx, value: bool, sp: Source_Span) -> ^Expr {
    return new_expr(c, sp, type_bool(), Bool_Lit{value})
}

@(private)
collection_store :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, dest, value: ^Expr, sp: Source_Span) {
    if is_invalid(dest) || is_invalid(value) || c.m.refused {
        return
    }
    local := dest.node.(Local_Ref).id
    push_stmt(c, out, sp, Assign{Place{root = .Local, local = local, type = dest.type}, value})
}
