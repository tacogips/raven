package ir

import "core:odin/ast"
import "core:strings"

@(private)
PTR_PREFIX :: "__raven_pointer_"

@(private)
Ptr_Layout :: struct {
    handle, pointee: Type,
    span: Source_Span,
}

@(private)
Ptr_Target :: struct {
    pointee: Type,
    local: int,
    alive: int, // -1 for stack storage
}

@(private)
ptr_pointee :: proc(c: ^Ctx, handle: Type) -> Type {
    if handle.kind == .Struct && strings.has_prefix(handle.name, PTR_PREFIX) {
        for layout in c.ptr_layouts {
            if layout.handle.name == handle.name {
                return layout.pointee
            }
        }
    }
    return {}
}

@(private)
ptr_handle_type :: proc(c: ^Ctx, pointee: Type, sp: Source_Span) -> Type {
    for layout in c.ptr_layouts {
        if types_equal(layout.pointee, pointee) {
            return layout.handle
        }
    }
    name, err := strings.concatenate({PTR_PREFIX, type_string(pointee)}, c.m.alloc)
    fields, field_err := make([]Field_Decl, 2, c.m.alloc)
    if err != nil || field_err != nil || len(c.m.structs) == cap(c.m.structs) {
        refused_expr(c, sp)
        return {}
    }
    fields[0] = {"alloc_id", type_int(.U32), sp}
    fields[1] = {"offset", type_int(.U32), sp}
    handle := Type{kind = .Struct, name = name}
    if _, append_err := append(&c.ptr_layouts, Ptr_Layout{handle, pointee, sp}); append_err != nil {
        refused_expr(c, sp)
        return {}
    }
    if _, append_err := append(&c.m.structs, Struct_Decl{name = name, span = sp, fields = fields}); append_err != nil {
        refused_expr(c, sp)
        return {}
    }
    return handle
}

@(private)
ptr_type_syntax :: proc(c: ^Ctx, elem: ^ast.Expr) -> (Type, bool) {
    // A named record is an identity even while its own fields are being resolved.
    x := ast.unparen_expr(elem)
    if id, ident := x.derived_expr.(^ast.Ident); ident {
        if entry, found := c.by_name[id.name]; found && entry.kind == .Struct {
            return Type{kind = .Struct, name = entry.name}, true
        }
        if id.name == "bool" {
            return type_bool(), true
        }
        if k, fixed := int_kind_from_name(id.name); fixed {
            return type_int(k), true
        }
        if entry, found := c.by_name[id.name]; found && (entry.kind == .Alias || entry.kind == .Unknown) {
            if t, ok := resolve_type(c, x, .Local); ok && ptr_storage_type(c, t) {
                return t, true
            }
        }
    }
    diag_node(c, .E_RAW_POINTER, elem, "a shared pointer requires a bool, fixed-width integer, or named record pointee")
    return {}, false
}

@(private)
ptr_storage_type :: proc(c: ^Ctx, t: Type) -> bool {
    #partial switch t.kind {
    case .Bool, .Int:
        return true
    case .Struct:
        return ptr_pointee(c, t).kind == .Invalid && collection_layout(c, t).kind == .None
    case:
        return false
    }
}

@(private)
ptr_record_storage :: proc(c: ^Ctx, t: Type) -> bool {
    if !ptr_storage_type(c, t) {
        return false
    }
    if t.kind != .Struct {
        return true
    }
    sd := find_struct(c.m, t.name) // lifetime: module owns the reserved structure table
    if sd == nil || len(sd.fields) == 0 {
        return false
    }
    for field in sd.fields {
        if ptr_pointee(c, field.type).kind == .Invalid && !ptr_record_storage(c, field.type) {
            return false
        }
    }
    return true
}

@(private)
ptr_contains :: proc(c: ^Ctx, t: Type) -> bool {
    if ptr_pointee(c, t).kind != .Invalid {
        return true
    }
    #partial switch t.kind {
    case .Struct:
        if sd := find_struct(c.m, t.name); sd != nil {
            for field in sd.fields {
                if ptr_contains(c, field.type) {
                    return true
                }
            }
        }
    case .Array, .Slice:
        return ptr_contains(c, t.elem^)
    case:
    }
    return false
}

@(private)
ptr_validate_layouts :: proc(c: ^Ctx) {
    for layout in c.ptr_layouts {
        if !ptr_record_storage(c, layout.pointee) {
            diag(c, .E_RAW_POINTER, layout.span, "shared pointer storage requires a nonempty record of supported fields")
        }
    }
}

@(private)
ptr_nil_syntax :: proc(e: ^ast.Expr) -> bool {
    id, ident := ast.unparen_expr(e).derived_expr.(^ast.Ident)
    return ident && id.name == "nil"
}
