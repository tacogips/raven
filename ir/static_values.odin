package ir

import "core:fmt"
import "core:odin/ast"

@(private)
choose_when :: proc(c: ^Ctx, w: ^ast.When_Stmt) -> ^ast.Stmt {
    c.m.value_extensions = true
    previous := c.when_ctx
    c.when_ctx = true
    defer c.when_ctx = previous
    for current := w; current != nil; {
        if cmp, binary := ast.unparen_expr(current.cond).derived_expr.(^ast.Binary_Expr);
           binary && c.subst != nil && (when_type_parameter(c, cmp.left) || when_type_parameter(c, cmp.right)) {
            diag_node(c, .E_WHEN, current, "when comparisons on polymorphic types are not supported")
            return nil
        }
        cond := lower_expr(c, current.cond, type_bool())
        if is_invalid(cond) || cond.type.kind != .Bool || !is_const_expr(cond) {
            diag_node(c, .E_WHEN, current.cond, "when needs a statically evaluable boolean condition")
            return nil
        }
        value, ok := const_int_value(c, cond)
        if !ok do return nil
        if value != 0 do return current.body
        alternate := current.else_stmt
        if alternate == nil do return nil
        next, chain := alternate.derived_stmt.(^ast.When_Stmt)
        if !chain do return alternate
        current = next
    }
    return nil
}

@(private = "file")
when_type_parameter :: proc(c: ^Ctx, operand: ^ast.Expr) -> bool {
    id, ident := ast.unparen_expr(operand).derived_expr.(^ast.Ident)
    if !ident do return false
    if c.fn != nil {
        if _, local := lookup_local(c.fn, id.name); local || id.name in c.fn.promoted do return false
    }
    item, found := subst_find(c.subst, id.name)
    return found && item.bound && item.arg.is_type
}

@(private)
collect_static_branch :: proc(c: ^Ctx, chosen: ^ast.Stmt) {
    if chosen == nil || c.m.refused do return
    if block, ok := chosen.derived_stmt.(^ast.Block_Stmt); ok {
        for decl in block.stmts {
            if _, conditional := decl.derived_stmt.(^ast.When_Stmt); !conditional do collect_decl(c, decl, false)
        }
        for decl in block.stmts {
            if _, conditional := decl.derived_stmt.(^ast.When_Stmt); conditional do collect_decl(c, decl, false)
        }
    } else {
        collect_decl(c, chosen, false)
    }
}

@(private)
target_comparison :: proc(c: ^Ctx, b: ^ast.Binary_Expr, span: Source_Span) -> (^Expr, bool) {
    left, right := ast.unparen_expr(b.left), ast.unparen_expr(b.right)
    id, is_id := left.derived_expr.(^ast.Ident)
    if !is_id || (id.name != "ODIN_OS" && id.name != "ODIN_ARCH") {
        left, right = right, left
        id, is_id = left.derived_expr.(^ast.Ident)
    }
    if !is_id || (id.name != "ODIN_OS" && id.name != "ODIN_ARCH") do return nil, false
    if c.fn != nil {
        if _, shadowed := lookup_local(c.fn, id.name); shadowed do return nil, false
    }
    if id.name in c.by_name do return nil, false
    member, member_ok := right.derived_expr.(^ast.Implicit_Selector_Expr)
    if !member_ok || (b.op.kind != .Cmp_Eq && b.op.kind != .Not_Eq) {
        diag(c, .E_WHEN, span, "target constants must be compared with a target enum member")
        return invalid_expr(c, span), true
    }
    valid, matches: bool
    if id.name == "ODIN_OS" {
        for os in type_of(ODIN_OS) {
            if fmt.tprintf("%v", os) == member.field.name {
                valid, matches = true, os == ODIN_OS
                break
            }
        }
    } else {
        for arch in type_of(ODIN_ARCH) {
            if fmt.tprintf("%v", arch) == member.field.name {
                valid, matches = true, arch == ODIN_ARCH
                break
            }
        }
    }
    if !valid || ODIN_OS == .Unknown || ODIN_ARCH == .Unknown {
        diag(c, .E_WHEN, span, "cannot resolve target comparison")
        return invalid_expr(c, span), true
    }
    c.m.target_os = intern(c, fmt.tprintf("%v", ODIN_OS))
    c.m.target_arch = intern(c, fmt.tprintf("%v", ODIN_ARCH))
    if b.op.kind == .Not_Eq do matches = !matches
    return new_expr(c, span, type_bool(), Bool_Lit{matches}), true
}

@(private)
resolve_literal_type :: proc(c: ^Ctx, n: ^ast.Comp_Lit) -> (Type, bool) {
    ty := ast.unparen_expr(n.type)
    if arr, is_arr := ty.derived_expr.(^ast.Array_Type); c.advanced && is_arr && arr.len != nil && arr.tag == nil {
        if q, inferred := arr.len.derived_expr.(^ast.Unary_Expr); inferred && q.op.kind == .Question {
            length := len(n.elems)
            if length < 1 || length > MAX_STATIC_ARRAY_LEN {
                diag_node(c, .E_ARRAY_LEN, arr.len, "array length %d is outside 1..%d", length, MAX_STATIC_ARRAY_LEN)
                return {}, false
            }
            elem, ok := resolve_type(c, arr.elem, .Elem)
            if !ok do return {}, false
            return type_array(elem, length, c.m.alloc)
        }
    }
    return resolve_type(c, ty, .Local)
}

@(private)
fold_literal :: proc(c: ^Ctx, e: ^Expr) -> ^Expr {
    if is_invalid(e) do return e
    if !is_const_expr(e) {
        diag(c, .E_NOT_CONST, e.span, "not a constant expression")
        return invalid_expr(c, e.span)
    }
    value, fault := eval_const_expr(c.m, e, context.temp_allocator)
    if fault.kind != .None {
        diag(c, .E_CONST_RANGE, e.span, "constant expression fails: %v", fault.kind)
        return invalid_expr(c, e.span)
    }
    return literal_from_value(c, e.type, e.span, value)
}

// lifetime: e and its children belong to the module arena.
@(private)
is_folded_literal :: proc(e: ^Expr) -> bool {
    if e == nil do return false
    #partial switch n in e.node {
    case Int_Lit, Bool_Lit, Enum_Lit:
        return true
    case Struct_Lit:
        for f in n.fields {
            if !is_folded_literal(f.value) do return false
        }
        return true
    case Array_Lit:
        for el in n.elems {
            if !is_folded_literal(el) do return false
        }
        return true
    }
    return false
}

@(private = "file")
literal_from_value :: proc(c: ^Ctx, t: Type, span: Source_Span, value: Value) -> ^Expr {
    #partial switch t.kind {
    case .Int, .Untyped_Int:
        return new_expr(c, span, t, Int_Lit{value.i})
    case .Bool:
        return new_expr(c, span, t, Bool_Lit{value.i != 0})
    case .Enum:
        if ed := find_enum(c.m, t.name); ed != nil {
            for member in ed.members {
                if member.value == value.i {
                    return new_expr(c, span, t, Enum_Lit{t.name, member.name, value.i})
                }
            }
        }
    case .Struct:
        sd := find_struct(c.m, t.name)
        fields, err := make([]Field_Init, len(sd.fields))
        if err != nil do return refused_expr(c, span)
        for field, i in sd.fields {
            item := literal_from_value(c, field.type, span, value.fields[i])
            if is_invalid(item) do return item
            fields[i] = Field_Init{field.name, item}
        }
        return new_expr(c, span, t, Struct_Lit{fields = fields})
    case .Array:
        elems, err := make([]^Expr, t.array_len)
        if err != nil do return refused_expr(c, span)
        for item, i in value.elems {
            elems[i] = literal_from_value(c, t.elem^, span, item)
            if is_invalid(elems[i]) do return elems[i]
        }
        return new_expr(c, span, t, Array_Lit{elems})
    }
    diag(c, .E_NOT_CONST, span, "this value cannot appear in a constant literal")
    return invalid_expr(c, span)
}
